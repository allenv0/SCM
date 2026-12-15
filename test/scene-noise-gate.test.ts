import { expect, test } from "bun:test";
import {
	countSceneEvidence,
	exceedsSceneNoiseFraction,
	hasDiscriminativeSceneEvidence,
	SCENE_NOISE_FRACTION,
	SCENE_NOISE_MIN_SEGMENTS,
	type SceneSegment,
} from "../src/lib/scene-noise";

// Scene-noise gate (extracted from useMemorySearch): a query whose
// segment cosines clear the ranking cutoff almost everywhere has no
// discriminative evidence, so Scenes mode stands down. These synthetic
// vectors pin the gate arithmetic deterministically — the Electron
// scenenoise smoke now only proves enrichment + wiring with a slim
// fixture, since re-embedding a movie wall per run bought no extra
// gate coverage (and cost ~100 default-model embeds).
//
// qVec is +x; HOT rows are parallel (cosine 1 >= cutoff 0.5), COLD rows
// orthogonal (cosine 0). Fractions below are exact by construction.

const Q = new Float32Array([1, 0, 0, 0]);
const HOT = new Float32Array([1, 0, 0, 0]);
const COLD = new Float32Array([0, 1, 0, 0]);
const CUTOFF = 0.5;

function makeScene(
	videosRows: Float32Array[][],
	dim = 4,
): { videos: Map<string, SceneSegment[]>; rows: Float32Array[]; dim: number } {
	const rows: Float32Array[] = [];
	const videos = new Map<string, SceneSegment[]>();
	videosRows.forEach((videoRows, vi) => {
		const segs: SceneSegment[] = videoRows.map((row) => {
			const off = rows.length;
			rows.push(row);
			return { t: off, dur: 1, off, poster: off };
		});
		videos.set(`video-${vi}.mp4`, segs);
	});
	return { videos, rows, dim };
}

const mix = (hot: number, cold: number): Float32Array[] => [
	...Array.from({ length: hot }, () => HOT),
	...Array.from({ length: cold }, () => COLD),
];

test("scene-noise: genuine query (few hot) keeps discriminative evidence", () => {
	const scene = makeScene([mix(1, 9)]);
	expect(countSceneEvidence(scene, Q, CUTOFF)).toEqual({ total: 10, above: 1 });
	expect(hasDiscriminativeSceneEvidence(scene, Q, CUTOFF)).toBe(true);
});

test("scene-noise: fraction boundary is inclusive for discriminative", () => {
	// Exactly SCENE_NOISE_FRACTION (1/4) still counts as discriminative.
	const scene = makeScene([mix(1, 3)]);
	expect(hasDiscriminativeSceneEvidence(scene, Q, CUTOFF)).toBe(true);
	// 1/3 > 0.25 does not.
	expect(
		hasDiscriminativeSceneEvidence(makeScene([mix(1, 2)]), Q, CUTOFF),
	).toBe(false);
});

test("scene-noise: gibberish flood (most segments hot) stands down", () => {
	const scene = makeScene([mix(17, 3), mix(17, 3)]);
	expect(hasDiscriminativeSceneEvidence(scene, Q, CUTOFF)).toBe(false);
	expect(countSceneEvidence(scene, Q, CUTOFF)).toEqual({
		total: 40,
		above: 34,
	});
});

test("scene-noise: aggregation spans videos, not per-video fractions", () => {
	// Each video alone would be 1/2 hot; pooled 2/4 = 0.5 > fraction.
	const scene = makeScene([mix(1, 1), mix(1, 1)]);
	expect(countSceneEvidence(scene, Q, CUTOFF)).toEqual({ total: 4, above: 2 });
	expect(hasDiscriminativeSceneEvidence(scene, Q, CUTOFF)).toBe(false);
});

test("scene-noise: empty corpus has no discriminative evidence", () => {
	const scene = makeScene([]);
	expect(countSceneEvidence(scene, Q, CUTOFF)).toEqual({ total: 0, above: 0 });
	expect(hasDiscriminativeSceneEvidence(scene, Q, CUTOFF)).toBe(false);
});

test("scene-noise: dim-mismatched rows are not scored", () => {
	const wrongDim = new Float32Array([1, 0, 0]);
	const scene = makeScene([[HOT, wrongDim, COLD]]);
	expect(countSceneEvidence(scene, Q, CUTOFF)).toEqual({ total: 2, above: 1 });
});

test("scene-noise: Scenes-mode gate requires the minimum corpus", () => {
	expect(SCENE_NOISE_FRACTION).toBe(0.25);
	expect(SCENE_NOISE_MIN_SEGMENTS).toBe(20);
	// 100% hot but below the minimum corpus: gate stands down.
	expect(exceedsSceneNoiseFraction(19, 19)).toBe(false);
	// At the minimum corpus, > fraction trips; exactly fraction does not.
	expect(exceedsSceneNoiseFraction(20, 20)).toBe(true);
	expect(exceedsSceneNoiseFraction(20, 6)).toBe(true);
	expect(exceedsSceneNoiseFraction(20, 5)).toBe(false);
	expect(exceedsSceneNoiseFraction(0, 0)).toBe(false);
});
