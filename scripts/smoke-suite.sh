#!/usr/bin/env bash
# Run named smoke suites (see scripts/smoke-suites.sh for definitions and
# calibrated per-suite watchdog budgets). This is the entry point the
# sharded Gemma-native CI job (.github/workflows/ci.yml, battery-gemma)
# calls — one runner per shard, suites sequential within the shard.
#
#   bash scripts/smoke-suite.sh deep
#   bash scripts/smoke-suite.sh llms indexer gemma-slice
#   ELECTRON_SMOKE_MODEL_ID=embeddinggemma2-text-vision bash scripts/smoke-suite.sh e2e
#
# The fixture model defaults to CLIP (ELECTRON_SMOKE_MODEL_ID pin, see
# smoke-lib.sh); set ELECTRON_SMOKE_MODEL_ID yourself for a Gemma run —
# gemma-slice and indexer always exercise the shipped default regardless.
# SMOKE_LOG overrides the log path (CI sets it per shard).
set -u

if [ "$#" -lt 1 ]; then
	echo "usage: bash scripts/smoke-suite.sh <suite> [suite...]" >&2
	echo "suites: llms indexer gemma-slice e2e phase4 deep scenenoise migrate" >&2
	echo "        reimport watched failcache renamededupe youtube reveal cto grid" >&2
	exit 2
fi

LOG="${SMOKE_LOG:-/tmp/scm-smoke-suite.log}"
: >"$LOG"
FAILED=0

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/smoke-lib.sh
source scripts/smoke-lib.sh
# shellcheck source=scripts/smoke-suites.sh
source scripts/smoke-suites.sh

# Validate every name before launching anything.
for suite in "$@"; do
	fn="run_suite_$(printf '%s' "$suite" | tr '-' '_')"
	if ! declare -F "$fn" >/dev/null; then
		echo "unknown suite: $suite" >&2
		exit 2
	fi
done

step "build: renderer bundle (smokes run electron ., which serves dist/)"
bun run build >>"$LOG" 2>&1 || { tail -25 "$LOG"; FAILED=1; }

for suite in "$@"; do
	fn="run_suite_$(printf '%s' "$suite" | tr '-' '_')"
	"$fn" || FAILED=1
done

echo "" | tee -a "$LOG"
if [ "$FAILED" -eq 0 ]; then
	echo "SUITE PASSED ($*) — full log: $LOG" | tee -a "$LOG"
	cleanup_scratch
else
	echo "SUITE FAILED ($*) — full log: $LOG" | tee -a "$LOG"
	BUNDLE="$(collect_diagnostics)"
	[ -n "$BUNDLE" ] && echo "diagnostics bundle: $BUNDLE" | tee -a "$LOG"
	echo "scratch dirs kept for debugging:" | tee -a "$LOG"
	cat "$TMP_LIST" | tee -a "$LOG"
	exit 1
fi
