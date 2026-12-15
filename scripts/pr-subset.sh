#!/usr/bin/env bash
# PR-tier smoke subset (ts-migration plan, Tier 0.3).
#
# The cheapest real-Electron suites that exercise main-process wiring, run
# automatically on every PR that touches main-process paths (see ci.yml's
# `changes` job). The full battery (scripts/smoke-all.sh) stays on main
# pushes / nightly / manual dispatch — macOS runner minutes bill 10x.
#
#   build:  renderer bundle (main-process compile joins here at Stage A)
#   boot:   ELECTRON_SMOKE=1 — boot + protocol + renderer, then quit
#   cto:    prune guard, bin quarantine, atomic saves, sandbox, CSP, rank perf
#   reveal: source → library copy → null resolution (import + verify)
#
# Plumbing (watchdog, fixture pin, scratch tracking, diagnostics) comes
# from scripts/smoke-lib.sh — the same conventions as smoke-all.sh. Fresh
# libraries are pinned to CLIP via ELECTRON_SMOKE_MODEL_ID (the shipped
# Gemma default is covered by the battery's indexer smoke + gemma-slice
# and the nightly Gemma-native battery, not needed on every PR), and each
# suite runs under a watchdog (SCM_SMOKE_SUITE_TIMEOUT_S, default 900s,
# 0 disables) so one hang fails fast instead of eating the 40m job. A
# global budget (SCM_BATTERY_BUDGET_S, default 5400s) likewise stops
# launches past the budget so the run always reaches its summary.
set -u

LOG=/tmp/scm-pr-subset.log
: >"$LOG"
SUITE_TIMEOUT_S="${SCM_SMOKE_SUITE_TIMEOUT_S:-900}"
FAILED=0

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/smoke-lib.sh
source scripts/smoke-lib.sh

step "build: renderer bundle"
bun run build >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

step "electron: boot smoke (boot + protocol + renderer)"
TMP_BOOT="$(setup_tmp scm-pr-boot)"
electron_run "$TMP_BOOT" ELECTRON_SMOKE=1 || { tail -25 "$LOG"; FAILED=1; }

step "electron: cto — prune guard, bin quarantine, atomic saves, sandbox, CSP"
TMP_CTO="$(setup_tmp scm-pr-cto)"
electron_run "$TMP_CTO" ELECTRON_SMOKE=1 ELECTRON_SMOKE_CTO=1 || { tail -25 "$LOG"; FAILED=1; }

step "electron: reveal-target resolution (source → copy → null)"
TMP_REVEAL="$(setup_tmp scm-pr-reveal)"
REVEAL_DIR="$(new_dir scm-pr-reveal-src)"
electron_run "$TMP_REVEAL" ELECTRON_SMOKE_REVEAL=import REVEAL_TEST_DIR="$REVEAL_DIR" || { tail -25 "$LOG"; FAILED=1; }
mv "$REVEAL_DIR/source/fallback-test.jpg" "$REVEAL_DIR/source/moved-away.jpg"
electron_run "$TMP_REVEAL" ELECTRON_SMOKE_REVEAL=verify REVEAL_TEST_DIR="$REVEAL_DIR" || { tail -25 "$LOG"; FAILED=1; }

# Stage A linchpin: the packaged asar boot. Runs the real electron-builder
# --dir layout (unsigned, local electronDist) and launches the packaged
# binary with a scratch data dir — this is the only check that the shipped
# dist-main/ entry, preload emission, copied assets, and require(esm)
# inside the asar all resolve.
step "package: electron-builder --dir (unsigned)"
with_timeout "$SUITE_TIMEOUT_S" env CSC_IDENTITY_AUTO_DISCOVERY=false bunx electron-builder --mac --dir >>"$LOG" 2>&1 || { tail -30 "$LOG"; FAILED=1; }

step "packaged: boot smoke from the asar (dist-main entry)"
TMP_PKG="$(setup_tmp scm-pr-pkg)"
APP_BIN="$(ls -d "$ROOT"/dist-app/mac*/SCM.app/Contents/MacOS/SCM 2>/dev/null | head -1)"
if [ -n "$APP_BIN" ]; then
	with_timeout "$SUITE_TIMEOUT_S" env MEMORIES_DATA_DIR="$TMP_PKG" ELECTRON_SMOKE_MODEL_ID="$SMOKE_PIN_MODEL" ELECTRON_SMOKE=1 "$APP_BIN" >>"$LOG" 2>&1
	ok=$?
	tail -6 "$LOG"
	[ "$ok" -eq 0 ] || { tail -25 "$LOG"; FAILED=1; }
else
	echo "packaged app not found under dist-app/ — electron-builder --dir failed?" | tee -a "$LOG"
	FAILED=1
fi

echo "" | tee -a "$LOG"
if [ "$FAILED" -eq 0 ]; then
	echo "PR SUBSET PASSED — full log: $LOG" | tee -a "$LOG"
	cleanup_scratch
else
	echo "PR SUBSET FAILED — full log: $LOG" | tee -a "$LOG"
	BUNDLE="$(collect_diagnostics /tmp/scm-pr-subset-diagnostics.tgz)"
	[ -n "$BUNDLE" ] && echo "diagnostics bundle: $BUNDLE" | tee -a "$LOG"
	echo "scratch dirs kept for debugging:" | tee -a "$LOG"
	cat "$TMP_LIST" | tee -a "$LOG"
	exit 1
fi
