"use strict";

// Slimmed e2e half of the scene-noise regression test
// (ELECTRON_SMOKE=1 + ELECTRON_SMOKE_SCENENOISE=1). The gate arithmetic
// itself (a gibberish query embedding near the text centroid scores hot
// on almost every segment and must stand down; genuine queries must not)
// is covered deterministically — with synthetic segment vectors at exact
// fractions — by test/scene-noise-gate.test.ts against the extracted
// src/lib/scene-noise.ts gate. This suite's remaining job is the wiring
// it can't prove alone: real clips import, background enrichment produces
// segments under the active (possibly default-Gemma) model, and a genuine
// color query surfaces scene cards in the real renderer.
//
// History: this file used to import a 12-clip movie wall and assert the
// gibberish empty state end-to-end. That cost ~100 segment embeds per run
// (≈35m under the Gemma default on CI) to re-prove fraction arithmetic
// the unit test now pins exactly; the measured geometry notes are in
// the gate's source comment (src/lib/scene-noise.ts).

const path = require("path");
const fs = require("fs");
const cp = require("child_process");

module.exports = { runSceneNoiseTest };

// Two two-tone clips: each is two solid-color shots concatenated, so the
// enrichment pass still has to produce multi-shot segment sets, and the
// genuine query below has a same-color segment to find. (The movie-wall
// fixture this replaced is unnecessary now that the gate is unit-tested.)
const CLIP_COLORS = [
	["red", "coral"],
	["blue", "navy"],
];

// Positive control: measured on the original wall fixture this query
// clears the scene cutoff on ~5% of segments (well under
// SCENE_NOISE_FRACTION), so the gate keeps its hits — proving the
// fixture and gate discriminate instead of returning nothing for every
// query.
const GENUINE_QUERY = "red";

async function runSceneNoiseTest(ctx) {
	const { win } = ctx;
	if (!win) throw new Error("scenenoise: no window");
	if (!process.env.MEMORIES_DATA_DIR) {
		throw new Error(
			"ELECTRON_SMOKE_SCENENOISE requires MEMORIES_DATA_DIR (a temp dir)",
		);
	}

	let passed = 0;
	let failed = 0;
	const check = (name, fn) => {
		try {
			fn();
			passed++;
			console.log(`  ✓ ${name}`);
		} catch (err) {
			failed++;
			console.error(`  ✗ ${name}: ${err.message}`);
		}
	};
	const waitFor = async (fn, timeoutMs, label) => {
		const t0 = Date.now();
		while (Date.now() - t0 < timeoutMs) {
			try {
				if (fn()) return;
			} catch {
				/* keep polling */
			}
			await new Promise((r) => setTimeout(r, 500));
		}
		throw new Error(`timed out waiting for ${label}`);
	};

	// ---- fixture: movie-heavy clip wall -------------------------------
	console.log("[scenenoise] fixtures…");
	const tmp = fs.mkdtempSync(
		path.join(
			ctx.app?.getPath?.("temp") || require("os").tmpdir(),
			"scm-scenenoise-",
		),
	);
	const ffmpeg =
		require("../dist-main/indexer/ffmpeg-process.js").resolveFfmpeg();
	const files = [];
	for (const [i, [a, b]] of CLIP_COLORS.entries()) {
		const name = `noise-clip-${String(i).padStart(2, "0")}.mp4`;
		const file = path.join(tmp, name);
		const out = cp.spawnSync(
			ffmpeg,
			[
				"-y",
				"-f",
				"lavfi",
				"-i",
				`color=c=${a}:s=160x120:d=2`,
				"-f",
				"lavfi",
				"-i",
				`color=c=${b}:s=160x120:d=2`,
				"-filter_complex",
				"[0:v][1:v]concat=n=2:v=1:a=0",
				"-pix_fmt",
				"yuv420p",
				file,
			],
			{ encoding: "utf8" },
		);
		if (out.status !== 0 || !fs.existsSync(file)) {
			throw new Error(
				`fixture generation failed for ${name}: ${out.stderr.slice(-300)}`,
			);
		}
		files.push(file);
	}

	console.log("[scenenoise] import…");
	const res = await ctx.importPaths(files);
	check("import: all movie-heavy clips added", () => {
		if (res.added.length !== files.length) {
			throw new Error(
				`added ${res.added.length}/${files.length}: ${JSON.stringify(res)}`,
			);
		}
		if (res.errors.length > 0) {
			throw new Error(`import errors: ${JSON.stringify(res.errors)}`);
		}
	});

	// ---- wait for background enrichment --------------------------------
	console.log("[scenenoise] waiting for enrichment…");
	const modelId = ctx.loadLibrary().modelId;
	await waitFor(
		() => ctx.getEnrichQueue() === 0,
		1200000, // generous cap for the default model (EmbeddingGemma-2 CPU embed is ~5.8s/img); returns as soon as drained
		"enrichment queue drain",
	);
	await waitFor(
		() => {
			const c = ctx.loadSegments(modelId);
			if (!c.loaded) return false;
			for (const f of files) {
				const name = path.basename(f);
				const segs = c.videos.get(name);
				if (!segs || segs.length === 0) return false;
			}
			return true;
		},
		1200000, // generous cap for the default model; returns as soon as enriched
		"every clip enriched",
	);
	check("segments: every clip has scene segments", () => {
		const c = ctx.loadSegments(modelId);
		for (const f of files) {
			const name = path.basename(f);
			if (!c.videos.has(name) || c.videos.get(name).length === 0) {
				throw new Error(`${name} has no segments`);
			}
		}
	});

	// ---- drive the real renderer ---------------------------------------
	console.log("[scenenoise] renderer…");
	const out = await win.webContents.executeJavaScript(`
		(async () => {
			const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
			const input = () => document.querySelector('input[aria-label="Search memories"]');
			const setQuery = (q) => {
				const el = input();
				if (!el) return false;
				const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
				setter.call(el, q);
				el.dispatchEvent(new Event('input', { bubbles: true }));
				return true;
			};
			const tabByText = (t) => [...document.querySelectorAll('[role="tablist"] [role="tab"]')]
				.find((b) => (b.textContent || '').trim() === t);
			const alts = () => [...document.querySelectorAll('img[alt]')].map((i) => i.getAttribute('alt') || '');
			const bodyText = () => document.body.textContent || '';

			// Videos tab auto-arms Scenes mode.
			const videos = tabByText('Videos');
			if (!videos) return { error: 'Videos tab missing' };
			videos.click();
			const scenesBtn = document.querySelector('button[aria-label="Scenes search mode"]');
			if (scenesBtn) scenesBtn.click();
			await sleep(800);

			const search = async (q, timeoutMs) => {
				setQuery(q);
				// Wait for the scene search to settle: either scene cards
				// appear or the "No scene matches" empty state renders.
				const t0 = Date.now();
				let last = [];
				let state = '';
				while (Date.now() - t0 < timeoutMs) {
					await sleep(350);
					last = alts();
					state = bodyText();
					if (last.length > 0) return { cards: last };
					if (state.includes('No scene matches for')) return { cards: [], emptyState: true };
				}
				return { cards: last, state: state.slice(0, 120) };
			};

			const genuine = await search(${JSON.stringify(GENUINE_QUERY)}, 30000);

			// clear up: back to All, empty query
			const all = tabByText('All');
			if (all) all.click();
			const clear = document.querySelector('button[aria-label="Clear search"]');
			if (clear) clear.click();
			await sleep(800);
			return { genuine, alts: alts().slice(0, 5) };
		})()
	`);
	if (out.error) throw new Error(out.error);

	// Positive control: a genuine color query still surfaces scenes —
	// the enriched segments are wired through ranking to the renderer
	// (the gibberish/no-matches half of the old regression is now the
	// unit gate test's job; see header).
	check("genuine query still surfaces scene cards", () => {
		if (out.genuine.error) throw new Error(out.genuine.error);
		if (out.genuine.cards.length === 0) {
			throw new Error(
				`"${GENUINE_QUERY}" returned no scene cards: ${JSON.stringify(out.genuine)}`,
			);
		}
	});

	console.log(`[scenenoise] OK (${passed} passed, ${failed} failed)`);
	if (failed > 0) throw new Error(`${failed} scene-noise check(s) failed`);
}
