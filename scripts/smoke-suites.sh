# Suite definitions for the smoke battery — sourced by smoke-all.sh (runs
# every suite sequentially) and smoke-suite.sh (runs named suites, used by
# the sharded Gemma-native CI job). Each run_suite_<name> runs one suite
# (multi-launch suites keep their shared data dir inside the function) and
# returns non-zero on failure; callers aggregate into FAILED.
#
# Per-suite watchdog defaults below are calibrated for the SLOW model
# (EmbeddingGemma-2 on a GitHub macOS runner), from measured durations in
# the 2026-12-14 failed run plus headroom: model load + n_embeds ×
# per-embed × ~1.5. The same caps serve the CLIP-pinned tier, where suites
# finish far earlier (waitFor/watchdog both return on completion — a large
# cap costs nothing on a fast model). SCM_SMOKE_SUITE_TIMEOUT_S, when set,
# overrides every suite (induced-failure testing).
#
# Canonical suite names: llms indexer gemma-slice e2e phase4 deep
# scenenoise migrate reimport watched failcache renamededupe youtube
# reveal cto grid

run_suite_llms() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-900}"
	step "electron: llms — Settings UI click-path, downloaded states, evidence gate (self-skips while parked)"
	local tmp
	tmp="$(new_dir scm-ask-e2e)"
	electron_run "$tmp" ELECTRON_SMOKE_ASK=1
}

run_suite_indexer() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-900}"
	step "smoke: indexer worker (default EmbeddingGemma-2 model)"
	with_timeout "$SUITE_TIMEOUT_S" env TRANSFORMERS_CACHE="$MODELS" bun run smoke:indexer >>"$LOG" 2>&1
}

run_suite_gemma_slice() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-1500}"
	step "electron: gemma-slice — shipped-default (EmbeddingGemma-2) photo ranking + scene segments"
	local tmp
	tmp="$(setup_tmp scm-gemma-slice)"
	electron_run "$tmp" ELECTRON_SMOKE_GEMMA_SLICE=1 ELECTRON_SMOKE_MODEL_ID=embeddinggemma2-text-vision
}

run_suite_e2e() {
	# Warm + cold share one data dir (cold-start persistence is the point).
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-2700}"
	local tmp rc=0
	step "electron: e2e import + semantic ranking (warm)"
	tmp="$(setup_tmp scm-e2e)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_E2E=1 || rc=1
	step "electron: e2e cold-restart persistence (same data dir)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_E2E=1 ELECTRON_SMOKE_COLD=1 || rc=1
	return $rc
}

run_suite_phase4() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-2700}"
	step "electron: phase4 — scene pipeline + OCR + backfill + trays"
	local tmp
	tmp="$(setup_tmp scm-phase4)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_PHASE4=1
}

run_suite_deep() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-2700}"
	step "electron: deep — full-feature battery (33-file library, every UI path)"
	local tmp
	tmp="$(setup_tmp scm-deep)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_DEEP=1
}

run_suite_scenenoise() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-1500}"
	step "electron: scenenoise — slim enrichment + genuine-query wiring (gate logic: test/scene-noise-gate.test.ts)"
	local tmp
	tmp="$(setup_tmp scm-scenenoise)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_SCENENOISE=1
}

run_suite_migrate() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-2100}"
	step "electron: model migration round-trip + preload-all"
	local tmp
	tmp="$(setup_tmp scm-migrate)"
	electron_run "$tmp" ELECTRON_SMOKE_MIGRATE=1
}

run_suite_reimport() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-900}"
	step "electron: re-import skip semantics"
	local tmp src
	tmp="$(setup_tmp scm-reimport)"
	src="$(new_dir scm-reimport-src)"
	electron_run "$tmp" ELECTRON_SMOKE_REIMPORT=1 REIMPORT_TEST_DIR="$src"
}

run_suite_watched() {
	# Import and launch-sync phases share one data dir + watch src dir.
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-1800}"
	local tmp src rc=0
	step "electron: watched-folder — import a folder, auto-watch it, live-sync"
	tmp="$(setup_tmp scm-watched)"
	src="$(new_dir scm-watch-src)"
	electron_run "$tmp" ELECTRON_SMOKE_WATCHED=import WATCH_TEST_DIR="$src" || rc=1
	step "electron: watched-folder — launch sync imports the new file (same data dir)"
	electron_run "$tmp" ELECTRON_SMOKE_WATCHED=sync WATCH_TEST_DIR="$src" || rc=1
	return $rc
}

run_suite_failcache() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-900}"
	step "electron: failure cache — poison file retried 3×, then skipped until changed"
	local tmp src
	tmp="$(setup_tmp scm-failcache)"
	src="$(new_dir scm-failcache-src)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_FAILCACHE=1 FAILCACHE_TEST_DIR="$src"
}

run_suite_renamededupe() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-1200}"
	step "electron: rename dedupe — renamed file skipped by content hash"
	local tmp src
	tmp="$(setup_tmp scm-renamededupe)"
	src="$(new_dir scm-renamededupe-src)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_RENAMEDEDUPE=1 RENAMEDEDUPE_TEST_DIR="$src"
}

run_suite_youtube() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-2100}"
	step "electron: youtube — merge, info-lookup, backfill, silent-repair, archive-clear (offline fixtures)"
	local tmp
	tmp="$(setup_tmp scm-youtube)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_YOUTUBE=1
}

run_suite_reveal() {
	# Import and verify phases share one data dir + source dir (the
	# fallback source file is moved away between launches).
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-1500}"
	local tmp src rc=0
	step "electron: reveal-target resolution (source → copy → null)"
	tmp="$(setup_tmp scm-reveal)"
	src="$(new_dir scm-reveal-src)"
	electron_run "$tmp" ELECTRON_SMOKE_REVEAL=import REVEAL_TEST_DIR="$src" || rc=1
	mv "$src/source/fallback-test.jpg" "$src/source/moved-away.jpg"
	electron_run "$tmp" ELECTRON_SMOKE_REVEAL=verify REVEAL_TEST_DIR="$src" || rc=1
	return $rc
}

run_suite_cto() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-1200}"
	step "electron: cto — Week-1 fixes (prune guard, bin quarantine, atomic saves, sandbox, CSP, rank perf)"
	local tmp
	tmp="$(setup_tmp scm-cto)"
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_CTO=1
}

run_suite_grid() {
	SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-1800}"
	step "electron: grid — 50k-row virtualization (bounded tiles, reachable ends, stable span)"
	local tmp rc=0
	tmp="$(setup_tmp scm-grid)"
	with_timeout "$SUITE_TIMEOUT_S" env MEMORIES_DATA_DIR="$tmp" node "$ROOT/scripts/perf-grid-fixture.js" >>"$LOG" 2>&1 || rc=1
	electron_run "$tmp" ELECTRON_SMOKE=1 ELECTRON_SMOKE_GRID=1 || rc=1
	return $rc
}
