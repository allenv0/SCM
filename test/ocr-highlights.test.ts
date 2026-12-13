import { expect, test } from "bun:test";
import {
	matchingOcrWordBoxes,
	projectOcrBoxesForCover,
} from "../src/lib/ocrHighlights";

const words = [
	{ text: "AI", x: 0.1, y: 0.2, w: 0.08, h: 0.06 },
	{ text: "AI-powered", x: 0.2, y: 0.2, w: 0.24, h: 0.06 },
	{ text: "painting", x: 0.1, y: 0.4, w: 0.2, h: 0.06 },
	{ text: "Research", x: 0.1, y: 0.6, w: 0.2, h: 0.06 },
];

test("OCR highlights match complete query words, not incidental substrings", () => {
	expect(matchingOcrWordBoxes("AI", words).map((word) => word.text)).toEqual([
		"AI",
		"AI-powered",
	]);
});

test("OCR highlights include every visible word from a multi-word query", () => {
	expect(
		matchingOcrWordBoxes("ai research", words).map((word) => word.text),
	).toEqual(["AI", "AI-powered", "Research"]);
});

test("OCR highlights tolerate punctuation and hyphens in the query", () => {
	expect(matchingOcrWordBoxes("ai,", words).map((word) => word.text)).toEqual([
		"AI",
		"AI-powered",
	]);
	expect(
		matchingOcrWordBoxes("ai-powered", words).map((word) => word.text),
	).toEqual(["AI", "AI-powered"]);
});

test("substring mode explains the OCR tab's substring ranking", () => {
	// The OCR tab ranks "ai" against any text containing it, so its boxes
	// must light the containing words ("painting") — otherwise ranked
	// results render with no annotation at all.
	expect(
		matchingOcrWordBoxes("ai", words, { substring: true }).map((w) => w.text),
	).toEqual(["AI", "AI-powered", "painting"]);
	// Files mode keeps whole-word semantics: no box for the "ai" inside
	// "painting".
	expect(matchingOcrWordBoxes("ai", words).map((w) => w.text)).toEqual([
		"AI",
		"AI-powered",
	]);
});

test("projectOcrBoxesForCover preserves coords for 4:3 and unknown aspect ratios", () => {
	const box = [{ text: "AI", x: 0.2, y: 0.3, w: 0.1, h: 0.05 }];
	expect(projectOcrBoxesForCover(box, null)).toEqual({
		objectPosition: "50% 50%",
		boxes: box,
	});
	expect(projectOcrBoxesForCover(box, 4 / 3)).toEqual({
		objectPosition: "50% 50%",
		boxes: box,
	});
});

test("projectOcrBoxesForCover pans and rescales tall portrait screenshots accurately", () => {
	// 9:16 portrait image (naturalAspect = 0.5625) inside 4:3 container:
	// visibleH = 0.5625 / (4/3) = 0.421875. Word near top (y=0.10, h=0.04)
	// pins crop to top (objectPosition 50% 0.00%) and scales y, h by 1 / visibleH.
	const topWord = [{ text: "Header", x: 0.2, y: 0.1, w: 0.2, h: 0.04 }];
	const res = projectOcrBoxesForCover(topWord, 9 / 16, 4 / 3);
	expect(res.objectPosition).toBe("50% 0.00%");
	expect(res.boxes).toHaveLength(1);
	expect(res.boxes[0]!.y).toBeCloseTo(0.1 / 0.421875, 5);
	expect(res.boxes[0]!.h).toBeCloseTo(0.04 / 0.421875, 5);
	expect(res.boxes[0]!.x).toBe(0.2);
	expect(res.boxes[0]!.w).toBe(0.2);

	// Word outside the visible vertical crop is omitted instead of mispositioned.
	const twoWords = [
		{ text: "Top", x: 0.2, y: 0.05, w: 0.1, h: 0.03 },
		{ text: "Bottom", x: 0.2, y: 0.9, w: 0.15, h: 0.03 },
	];
	expect(
		projectOcrBoxesForCover(twoWords, 9 / 16, 4 / 3).boxes.map((b) => b.text),
	).toEqual(["Top"]);
});

test("projectOcrBoxesForCover pans and rescales ultrawide screenshots accurately", () => {
	// 21:9 ultrawide image (naturalAspect = 21/9) inside 4:3 container:
	// visibleW = (4/3) / (21/9) = 4/7. Word at right edge (x=0.90, w=0.08)
	// clamps crop to right (objectPosition 100.00% 50%).
	const rightWord = [{ text: "End", x: 0.9, y: 0.4, w: 0.08, h: 0.05 }];
	const res = projectOcrBoxesForCover(rightWord, 21 / 9, 4 / 3);
	expect(res.objectPosition).toBe("100.00% 50%");
	expect(res.boxes).toHaveLength(1);
	const visibleW = 4 / 3 / (21 / 9);
	const cropLeft = 1 - visibleW;
	expect(res.boxes[0]!.x).toBeCloseTo((0.9 - cropLeft) / visibleW, 5);
	expect(res.boxes[0]!.w).toBeCloseTo(0.08 / visibleW, 5);
	expect(res.boxes[0]!.y).toBe(0.4);
	expect(res.boxes[0]!.h).toBe(0.05);
});
