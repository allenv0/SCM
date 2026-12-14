"use strict";

// Default-model slice smoke (ELECTRON_SMOKE_GEMMA_SLICE=1 + an isolated
// MEMORIES_DATA_DIR): proves the SHIPPED default model end-to-end — photo
// embeds rank correctly and a video clip gets real scene segments — without
// paying EmbeddingGemma-2's ~5.8s/img CPU cost across the whole battery
// (scripts/smoke-all.sh pins the other suites to CLIP via
// ELECTRON_SMOKE_MODEL_ID; this suite opts back into the default).
//
// Ordering is load-bearing: the photo queries run BEFORE the clip import,
// because queries share the one indexer worker with background enrichment
// (180s askIndexer cap in main/ipc/pool.ts) — a query queued behind a
// Gemma segment batch times out. Import-query first, enrich-poll second.

const fs = require("fs");
const path = require("path");
const { solidJpg, poll } = require("./helpers.js");

const EXPECTED_MODEL_ID = "embeddinggemma2-text-vision";

async function runGemmaSliceTest(ctx) {
	const { app, importPaths, loadLibrary, askIndexer, cosine, loadSegments } =
		ctx;
	if (!process.env.MEMORIES_DATA_DIR) {
		throw new Error("MEMORIES_DATA_DIR is required (test isolation)");
	}
	const tmp = fs.mkdtempSync(
		path.join(app.getPath("temp"), "scm-gemma-slice-"),
	);

	// Photo ranking under the default model (same fixtures/queries as the
	// warm e2e core, scripts/e2e/e2e.js runE2E).
	const blue = await solidJpg(tmp, "blue-square.jpg", [40, 80, 220], 96);
	const red = await solidJpg(tmp, "red-square.jpg", [220, 60, 50], 96);
	const res = await importPaths([blue, red]);
	if (res.added.length !== 2 || res.errors.length !== 0) {
		throw new Error(`photo import failed: ${JSON.stringify(res)}`);
	}

	const l = loadLibrary();
	if (l.modelId !== EXPECTED_MODEL_ID) {
		throw new Error(
			`slice must run under the shipped default ${EXPECTED_MODEL_ID}, got ${l.modelId} (ELECTRON_SMOKE_MODEL_ID pin leaked into this suite?)`,
		);
	}
	const blueIdx = l.filenames.indexOf("blue-square.jpg");
	const redIdx = l.filenames.indexOf("red-square.jpg");
	if (blueIdx === -1 || redIdx === -1) {
		throw new Error("filenames missing from library");
	}

	const qBlue = await askIndexer({
		type: "embed-query",
		text: "a blue square",
	});
	const qRed = await askIndexer({ type: "embed-query", text: "a red square" });
	if (!qBlue.vec || !qRed.vec) throw new Error("query embed failed");
	const bBlue = cosine(qBlue.vec, l.embeddings[blueIdx]);
	const bRed = cosine(qBlue.vec, l.embeddings[redIdx]);
	const rBlue = cosine(qRed.vec, l.embeddings[blueIdx]);
	const rRed = cosine(qRed.vec, l.embeddings[redIdx]);
	console.log(
		`[gemma-slice] "a blue square": blue=${bBlue.toFixed(3)} red=${bRed.toFixed(3)}`,
	);
	console.log(
		`[gemma-slice] "a red square":  blue=${rBlue.toFixed(3)} red=${rRed.toFixed(3)}`,
	);
	if (!(bBlue > bRed))
		throw new Error(`blue query ranked wrong (${bBlue} vs ${bRed})`);
	if (!(rRed > rBlue))
		throw new Error(`red query ranked wrong (${rRed} vs ${rBlue})`);
	console.log("[gemma-slice] photo ranking under default model OK");

	// One solid-color clip: background enrichment must produce scene
	// segments with the default model (the video embed path). The segment
	// budget floors every video at MIN_SEGMENTS=8 rows (see e2e.js); >=4
	// proves multi-frame embeds ran without pinning the exact budget here.
	let ffmpeg;
	try {
		ffmpeg =
			require("../../dist-main/indexer/ffmpeg-process.js").resolveFfmpeg();
	} catch {
		ffmpeg = null;
	}
	if (!ffmpeg) {
		console.warn("[gemma-slice] no ffmpeg, skipping video segment check");
		return;
	}
	const cp = require("child_process");
	const clip = path.join(tmp, "gemma-clip.mp4");
	const gen = cp.spawnSync(
		ffmpeg,
		[
			"-y",
			"-f",
			"lavfi",
			"-i",
			"color=c=green:s=96x96:d=2",
			"-c:v",
			"libx264",
			"-pix_fmt",
			"yuv420p",
			"-movflags",
			"+faststart",
			clip,
		],
		{ encoding: "utf8" },
	);
	if (gen.status !== 0 || !fs.existsSync(clip)) {
		throw new Error(
			`gemma-clip fixture generation failed: ${String(gen.stderr).slice(-300)}`,
		);
	}
	const clipRes = await importPaths([clip]);
	if (clipRes.added.length !== 1) {
		throw new Error(`clip import failed: ${JSON.stringify(clipRes)}`);
	}

	// Generous cap: on a loaded CI runner a Gemma segment batch (file embed
	// + >=8 segment embeds) can take minutes; poll returns as soon as the
	// segments land, and the per-suite watchdog in smoke-all.sh is the
	// outer bound.
	const modelId = loadLibrary().modelId;
	await poll(
		() => {
			const c = loadSegments(modelId);
			return c.loaded && (c.videos.get("gemma-clip.mp4") || []).length >= 4;
		},
		900000,
		"gemma-clip scene enrichment (>=4 segments)",
	);
	const segs = loadSegments(modelId).videos.get("gemma-clip.mp4");
	console.log(
		`[gemma-slice] scene enrichment under default model OK (${segs.length} segments)`,
	);
}

module.exports = { runGemmaSliceTest };
