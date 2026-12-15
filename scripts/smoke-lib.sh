# Shared plumbing for the smoke scripts (smoke-all.sh, smoke-suite.sh,
# pr-subset.sh) — sourced, not executed. Owns: scratch-dir tracking, the
# per-suite watchdog, the fixture model pin, the global battery budget,
# and diagnostics collection.
#
# Configuration (env, all optional):
#   LOG                          full-log path (default /tmp/scm-battery.log)
#   SCM_SMOKE_PIN_MODEL          fixture model pin (default: $ELECTRON_SMOKE_MODEL_ID, else CLIP)
#   SCM_SMOKE_SUITE_TIMEOUT_S    per-suite watchdog seconds (0 disables;
#                                suite definitions set calibrated defaults when unset)
#   SCM_BATTERY_BUDGET_S         global wall budget (default 5400; 0 disables).
#                                Past it, electron_run refuses to launch and
#                                returns 124, so the caller always reaches its
#                                summary instead of a job-cap kill truncating
#                                the log mid-suite.
#
# Scratch dirs are tracked file-based (setup_tmp/new_dir run inside command
# substitution subshells, so a shell variable would not survive). Callers
# clean them on green via cleanup_scratch; on failure they are kept locally
# and their logs/JSON diagnostics are bundled by collect_diagnostics.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODELS="$HOME/Library/Application Support/scm/models"
OCR_DATA="$HOME/Library/Application Support/scm/ocr-data"
LOG="${LOG:-/tmp/scm-battery.log}"
SMOKE_PIN_MODEL="${SCM_SMOKE_PIN_MODEL:-${ELECTRON_SMOKE_MODEL_ID:-clip-vit-l14-336}}"
SUITE_TIMEOUT_S="${SUITE_TIMEOUT_S:-${SCM_SMOKE_SUITE_TIMEOUT_S:-1500}}"
BATTERY_BUDGET_S="${SCM_BATTERY_BUDGET_S:-5400}"
BUDGET_START_EPOCH="$(date +%s)"

FAILED="${FAILED:-0}"
STEP_NAME="${STEP_NAME:-}"
step() { STEP_NAME="$1"; echo ""; echo "=== $1 ===" | tee -a "$LOG"; }
note() { echo "    $1" | tee -a "$LOG"; }

TMP_LIST="$(mktemp /tmp/scm-smoke-dirs-XXXX)"
trap 'rm -f "$TMP_LIST"' EXIT
new_dir() {
	local d
	d="$(mktemp -d "/tmp/${1}-XXXX")"
	echo "$d" >>"$TMP_LIST"
	echo "$d"
}

# Fresh temp data dir with the model cache symlinked in (created on demand —
# a cold machine would otherwise get a dangling symlink). OCR traineddata is
# seeded ONLY when the host has files: pre-creating an empty ocr-data/ would
# mask the app's own cache-dir setup, which the deep smoke asserts.
setup_tmp() {
	local prefix="$1"
	local tmp
	tmp="$(new_dir "$prefix")"
	[ -d "$MODELS" ] || mkdir -p "$MODELS"
	ln -s "$MODELS" "$tmp/models"
	for f in "$OCR_DATA"/*.traineddata; do
		[ -e "$f" ] || continue
		[ -d "$tmp/ocr-data" ] || mkdir -p "$tmp/ocr-data"
		ln -s "$f" "$tmp/ocr-data/"
	done
	echo "$tmp"
}

cleanup_scratch() {
	local d
	while read -r d; do
		[ -n "$d" ] && rm -rf "$d"
	done <"$TMP_LIST"
}

# Bundle the small diagnostic files (per-suite logs + library JSON indexes)
# from every kept scratch dir. Deliberately excludes: the models symlink
# (1.9GB cache — tar stores the link itself, but exclude it explicitly),
# OCR traineddata symlinks, fixture media/posters (regenerable), and *.bin
# embedding payloads (the 50k-row grid fixture alone is ~150MB; counts and
# dims survive in the JSON). Prints the bundle path; creates nothing (and
# prints nothing) when no scratch dir has diagnostics.
collect_diagnostics() {
	local bundle="${1:-/tmp/scm-battery-diagnostics.tgz}"
	local listfile d
	listfile="$(mktemp /tmp/scm-diag-list-XXXX)"
	: >"$listfile"
	while read -r d; do
		[ -n "$d" ] && [ -d "$d" ] || continue
		[ -d "$d/logs" ] && find "$d/logs" -type f >>"$listfile" 2>/dev/null
		find "$d/library" -maxdepth 1 -type f -name '*.json' >>"$listfile" 2>/dev/null
	done <"$TMP_LIST"
	if [ -s "$listfile" ]; then
		(cd / && tar -czf "$bundle" -T "$listfile") 2>/dev/null || rm -f "$bundle"
	fi
	rm -f "$listfile"
	[ -f "$bundle" ] && echo "$bundle"
	return 0
}

# Watchdog: run "$@" in its own process group and kill the group (TERM,
# then KILL after a grace sleep) if it outlives $1 seconds; exit 124 on
# timeout, the child's own exit code otherwise. perl because macOS has no
# timeout(1) guarantee (stock runners ship neither timeout nor gtimeout).
with_timeout() {
	local secs="$1"
	shift
	if [ "$secs" = "0" ]; then
		"$@"
		return $?
	fi
	perl -e '
		my ($secs, @cmd) = @ARGV;
		my $pid = fork();
		if (!defined $pid) { exit 127; }
		if ($pid == 0) { setpgrp(0, 0); exec { $cmd[0] } @cmd; exit 127; }
		local $SIG{ALRM} = sub { kill("TERM", -$pid); sleep 2; kill("KILL", -$pid); exit 124; };
		alarm $secs;
		waitpid($pid, 0);
		my $st = $?;
		exit(($st & 127) ? 128 + ($st & 127) : ($st >> 8));
	' -- "$secs" "$@"
}

battery_budget_exhausted() {
	[ "$BATTERY_BUDGET_S" != "0" ] &&
		[ $(( $(date +%s) - BUDGET_START_EPOCH )) -gt "$BATTERY_BUDGET_S" ]
}

# One Electron launch: MEMORIES_DATA_DIR + whatever env flags are passed.
# (node_modules/.bin — npm adds it to PATH, a bare bash script does not.)
# "$@" carries NAME=value env pairs; env(1) applies them because stock macOS
# bash 3.2 mis-parses multiple EXPANDED assignment words — with
# MEMORIES_DATA_DIR="$tmp" "$@" "electron" ., bash would take the second
# expanded pair (ELECTRON_SMOKE=1) as the command and fail with "command not
# found".
electron_run() {
	local tmp="$1"
	shift
	if battery_budget_exhausted; then
		echo "    [skipped: battery budget exhausted (${BATTERY_BUDGET_S}s)] $STEP_NAME" >>"$LOG"
		tail -6 "$LOG"
		return 124
	fi
	# Fixture model pin: default to $SMOKE_PIN_MODEL unless the caller pins
	# its own via ELECTRON_SMOKE_MODEL_ID=... in "$@".
	local pin="$SMOKE_PIN_MODEL"
	local kv
	for kv in "$@"; do
		case "$kv" in
		ELECTRON_SMOKE_MODEL_ID=*) pin="${kv#ELECTRON_SMOKE_MODEL_ID=}" ;;
		esac
	done
	with_timeout "$SUITE_TIMEOUT_S" env MEMORIES_DATA_DIR="$tmp" ELECTRON_SMOKE_MODEL_ID="$pin" "$@" "$ROOT/node_modules/.bin/electron" . >>"$LOG" 2>&1
	local ok=$?
	# Per-step exit code: a suite can pass every assertion and still exit
	# non-zero (a late quit-drain error) — make that visible per step.
	echo "    [exit $ok] $STEP_NAME" >>"$LOG"
	tail -6 "$LOG"
	return $ok
}
