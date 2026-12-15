#!/usr/bin/env bash
# Super-ultra-deep verification battery: the core fail/pass smoke modes, each
# isolated in its own temp data dir (model cache symlinked in; OCR traineddata
# seeded only when the host has any — the first OCR downloads it, and the deep
# smoke then asserts it was actually cached). Every suite runs; the script
# exits non-zero if any failed (per-suite tails stay visible in the log).
#
# Suite definitions live in scripts/smoke-suites.sh (shared with the sharded
# Gemma-native CI job via scripts/smoke-suite.sh); plumbing (watchdog,
# fixture pin, global budget, diagnostics bundle) in scripts/smoke-lib.sh.
# This script keeps the unit steps inline and runs every suite sequentially.
#
#   unit:    full bun:test suite (test/) + curated node-style harnesses
#   smoke:   indexer worker (default EmbeddingGemma-2 embeds)
#   electron: e2e import + ranking (warm), then cold-restart persistence
#   electron: phase4 — scene pipeline + OCR + migration backfill + trays
#   electron: deep — the full-feature battery (33-file library, every UI)
#   electron: scenenoise — slim enrichment (gate logic: scene-noise-gate.test.ts)
#   electron: model migration round-trip + preload-all
#   electron: re-import skip semantics
#   electron: watched-folder auto-watch (persist + live sync + launch sync)
#   electron: failure cache (poison file retried 3×, then skipped until changed)
#   electron: rename dedupe (renamed file skipped by content hash)
#   electron: youtube (offline fixtures: merge, info-lookup, backfill, silent repair)
#   electron: reveal-target resolution (source → library copy → null)
#   electron: cto — Week-1 fixes (prune guard, bin quarantine, atomic saves, sandbox, CSP, rank perf)
#   electron: grid — 50k-row virtualization
#   electron: llms — Settings click-path (self-skips while parked)
#   electron: gemma-slice — shipped-default (EmbeddingGemma-2) ranking + segments
#
# Fixture model pin: every suite runs its fresh libraries under CLIP
# (ELECTRON_SMOKE_MODEL_ID, honored by the store only for smoke launches)
# except the gemma-slice and the standalone indexer smoke, which cover the
# shipped EmbeddingGemma-2 default. Gemma costs ~5.8s/img CPU vs CLIP's
# ~0.5s, which pushed this battery past the 120m CI job cap on 2026-12-14;
# the pin keeps the battery ~30m while the slice keeps the default path
# honest. The sharded Gemma-native battery (ci.yml battery-gemma) runs the
# same suites under Gemma nightly — see smoke-suite.sh. Override the pin
# with SCM_SMOKE_PIN_MODEL. Each suite runs under a calibrated watchdog
# (scripts/smoke-suites.sh; SCM_SMOKE_SUITE_TIMEOUT_S overrides, 0
# disables): a hung suite fails with exit 124 and the battery continues.
# A global budget (SCM_BATTERY_BUDGET_S, default 5400s) stops launches
# past the budget so the run always reaches this summary.
#
# Manual probes deliberately NOT in this battery (they need a real-library
# copy, or are benchmarks / screenshot reviews — see package.json smoke:*):
#   ELECTRON_SMOKE_OCR_HIGHLIGHT   scripts/e2e/ocr-highlight.js
#   ELECTRON_SMOKE_SEARCH_MATRIX   scripts/e2e/search-matrix.js
#   ELECTRON_SMOKE_UI_REVIEW       scripts/e2e/ui-review.js  (smoke:ui-review)
#   ELECTRON_SMOKE_PERF            test/perf-test.js         (smoke:perf)
set -u

LOG=/tmp/scm-battery.log
: >"$LOG"
FAILED=0

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/smoke-lib.sh
source scripts/smoke-lib.sh
# shellcheck source=scripts/smoke-suites.sh
source scripts/smoke-suites.sh

step "build: renderer bundle (smokes run electron ., which serves dist/)"
bun run build >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: full bun:test suite (test/ — node-style harnesses included)"
bun test test/ >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: scene-planning math"
bun run test:planning >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: watched-folder import chronology"
bun run test:import-order >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: image MIME sniffing (wrong-decoder crash guard)"
bun run test:mime-sniff >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: packaged-files guard (asar ships every prod require)"
bun run test:packaged-files >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: main-load harness (headless require of main.js, stubbed electron)"
bun run test:main-load >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: IPC bridge drift (table ↔ preload ↔ registration ↔ MemoriesBridge)"
bun run test:ipc-bridge >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: All/File media chronology"
bun run test:media-order >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: pumpEnrichment multi-chunk segment accumulation"
bun run test:pump-enrichment >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: pumpTranscription multi-chunk transcript accumulation"
bun run test:pump-transcription >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: transcript-fusion speech index (chunking, store, fusion, worker, contracts)"
bun run test:transcript-fusion >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: transcript-deep (clone proof, commit path, paging, stress, real speech)"
bun run test:transcript-deep >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: transcript-dialogue-rank (literal matrix, boost/gate, compact, backfill, real tower)"
bun run test:transcript-dialogue-rank >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: dialogue-exact v3 (stem keys, tiers, snippet/seek, caps, wiring)"
bun run test:dialogue-exact >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: transcribe-audio-probe (silent vs audio fixtures, stub repair)"
bun run test:transcribe-audio-probe >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: whisper-model ladder (parse, timeouts, worker, stamp, picker)"
bun run test:whisper-model >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "unit: Ask mode (LLM registry, evidence retrieval, sidecar lifecycle, scope parse)"
bun run test:ask >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

run_suite_llms || FAILED=1

step "unit: OCR CJK languages (worker filter/join, settings, langs wiring)"
bun run test/ocr-cjk.test.js >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }
bun run test/ocr-email-glue.test.js >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }
bun test test/cjk-tokens.test.ts >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }
bun test test/token-parity.test.ts >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }
bun test test/ipc-error.test.ts >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

run_suite_indexer || FAILED=1
run_suite_gemma_slice || FAILED=1
run_suite_e2e || FAILED=1
run_suite_phase4 || FAILED=1
run_suite_deep || FAILED=1
run_suite_scenenoise || FAILED=1
run_suite_migrate || FAILED=1
run_suite_reimport || FAILED=1
run_suite_watched || FAILED=1
run_suite_failcache || FAILED=1
run_suite_renamededupe || FAILED=1
run_suite_youtube || FAILED=1
run_suite_reveal || FAILED=1
run_suite_cto || FAILED=1
run_suite_grid || FAILED=1

echo "" | tee -a "$LOG"
if [ "$FAILED" -eq 0 ]; then
	echo "ALL SMOKES PASSED — full log: $LOG" | tee -a "$LOG"
	# Green run: leave nothing behind. A failed run keeps every scratch dir
	# (each electron_run tails its step into the log before we get here).
	cleanup_scratch
else
	echo "SOME SMOKES FAILED — full log: $LOG" | tee -a "$LOG"
	BUNDLE="$(collect_diagnostics)"
	[ -n "$BUNDLE" ] && echo "diagnostics bundle: $BUNDLE" | tee -a "$LOG"
	echo "scratch dirs kept for debugging:" | tee -a "$LOG"
	cat "$TMP_LIST" | tee -a "$LOG"
	exit 1
fi
