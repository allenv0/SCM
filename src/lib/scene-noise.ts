import { cosineSimilarity } from "@/lib/semanticUtils";

// One shot segment: t = midpoint frame to seek to, dur = shot span, off =
// row index into the shared segment bin, poster = scene-poster index
// (see DESIGN-SCENE-SEARCH.md §5 and media.ts scenePosterFor).
export interface SceneSegment {
	t: number;
	dur: number;
	off: number;
	poster: number;
}

// A query whose segments clear the scene ranking's own cutoff almost
// EVERYWHERE has no discriminative scene evidence — gibberish /
// ultra-generic queries embed near the text centroid, so every movie
// frame scores hot and the same long films (max over 128 shots each)
// surface for EVERY query. Measured on a real movie-heavy library:
// gibberish queries clear their cutoff on 30-50%+ of segments, genuine
// ones on <10% (a tiny solid-color fixture sits at ~7%). Above this
// fraction, Scenes mode returns "no scene match" and the files-mode
// scene pass stands down instead of wallpapering the grid with the same
// films.
export const SCENE_NOISE_FRACTION = 0.25;

// The fraction gate above is statistically meaningless on a tiny corpus —
// with a handful of segments each one is ~10% and any two-shot video trips
// it, so small libraries would get "no scene match" for genuine queries.
// Below this many scored segments the gate stands down and the ranking
// cutoff alone decides (movie-heavy libraries, where the gate matters,
// always clear it).
export const SCENE_NOISE_MIN_SEGMENTS = 20;

export interface SceneEvidenceIndex {
	videos: Map<string, SceneSegment[]>;
	rows: Float32Array[];
	dim: number;
}

// Count scored segments and how many clear `cutoff`. Rows with a dim
// mismatch are not scored (not counted in total) — same guard the inline
// loops in useMemorySearch have always applied.
export function countSceneEvidence(
	scene: SceneEvidenceIndex,
	qVec: Float32Array,
	cutoff: number,
): { total: number; above: number } {
	let total = 0;
	let above = 0;
	for (const segments of scene.videos.values()) {
		for (const seg of segments) {
			const row = scene.rows[seg.off];
			if (!row || row.length !== scene.dim) continue;
			total++;
			if (cosineSimilarity(qVec, row) >= cutoff) above++;
		}
	}
	return { total, above };
}

// Files-mode scene upgrade may only proceed when the query's scene
// evidence is discriminative: at most SCENE_NOISE_FRACTION of segments
// clear the SCENE RANKING'S OWN CUTOFF (the bar a hit must beat anyway).
// Genuine queries clear the cutoff on a handful of segments (<10% of a
// movie library; <25% on a tiny fixture), while gibberish floods it
// (30-50%+) — its "best scenes" are noise and the same long films (more
// shots = higher max over more draws) surface for every such query.
// Shared by search() (files-mode upgrade + rescue stand down) and
// searchScenes (via exceedsSceneNoiseFraction below). No segments at
// all = no evidence to upgrade on.
export function hasDiscriminativeSceneEvidence(
	scene: SceneEvidenceIndex,
	qVec: Float32Array,
	cutoff: number,
): boolean {
	const { total, above } = countSceneEvidence(scene, qVec, cutoff);
	if (total === 0) return false;
	return above / total <= SCENE_NOISE_FRACTION;
}

// Scenes-mode gate: uniformly hot segments (above the fraction over a
// corpus big enough for the fraction to mean anything) = "no scene
// matches". Counts are caller-supplied because Scenes mode pre-filters
// candidates at minScore before applying the ranking cutoff.
export function exceedsSceneNoiseFraction(
	scoredTotal: number,
	aboveCutoff: number,
): boolean {
	return (
		scoredTotal >= SCENE_NOISE_MIN_SEGMENTS &&
		aboveCutoff / scoredTotal > SCENE_NOISE_FRACTION
	);
}
