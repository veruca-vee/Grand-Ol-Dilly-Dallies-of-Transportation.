#!/usr/bin/env bash
# VERIFY ENGINE — the Godot-side checks METHOD.md requires on real hardware.
#
# METHOD.md: "a gate is done when its spec's checks print PASS in the project
# AND in the exported binary" and "Verification happens on the real surface
# (exported binary, Vee's hardware) not just the editor project."
#
# A cloud session cannot do this: it has no permission to execute the engine.
# So this runs on the box. One command, one log, each stage recorded as
# passed / failed / skipped-with-a-reason — nothing silently dropped.
#
#   bash tools/verify_engine.sh                 # uses `godot` from PATH
#   GODOT="flatpak run org.godotengine.Godot" bash tools/verify_engine.sh
#   GODOT=/path/to/Godot_v4.7.2-stable_linux.x86_64 bash tools/verify_engine.sh
#
# Writes: verify-<stamp>.log next to the repo (gitignored dir, see below).
# Paste the SUMMARY block into SKELETON.md, or hand the log to Claude/Hexe.

set -u

GODOT="${GODOT:-godot}"
WANT_VERSION="4.7.2"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE="$REPO/engine"
STAMP="$(date -u +%Y%m%d-%H%M%S)"
LOGDIR="$REPO/verify"
LOG="$LOGDIR/verify-$STAMP.log"
mkdir -p "$LOGDIR"

declare -a NAMES=() RESULTS=()

say()  { printf '%s\n' "$*" | tee -a "$LOG"; }
head2() { say ""; say "===== $* ====="; }

record() { NAMES+=("$1"); RESULTS+=("$2"); }

# Run a stage, tee everything, record pass/fail by exit code.
stage() {
  local name="$1"; shift
  head2 "$name"
  say "\$ $*"
  if "$@" >>"$LOG" 2>&1; then
    record "$name" "PASSED"
  else
    record "$name" "FAILED (exit $?)"
  fi
  tail -n 25 "$LOG"
}

skip() { head2 "$1"; say "SKIPPED: $2"; record "$1" "SKIPPED ($2)"; }

say "G.O.D.O.T engine verification — $STAMP (UTC)"
say "repo:   $REPO"
say "commit: $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo '(not a git checkout)')"
say "godot:  $GODOT"

# ---------- 0. the engine exists and is the right version ----------
head2 "engine version"
if ! VER="$($GODOT --version 2>&1)"; then
  say "FATAL: cannot run '$GODOT'. Set GODOT= to your binary or flatpak command."
  say "       Bluefin note: a Flatpak install is usually"
  say "       GODOT=\"flatpak run org.godotengine.Godot\""
  exit 1
fi
say "$VER"
case "$VER" in
  ${WANT_VERSION}*) say "version OK (project.godot declares config/features \"4.7\")" ;;
  *) say "WARNING: expected ${WANT_VERSION}, got '$VER'. Results below are for THAT version." ;;
esac

# ---------- 1. import (builds the class cache; required once) ----------
stage "import"    $GODOT --headless --path "$ENGINE" --import

# ---------- 2. project autotest — the 9 AUTOTEST lines ----------
stage "autotest"  $GODOT --headless --path "$ENGINE" -- --autotest

# ---------- 3. smoketest — the Engine Core port proof ----------
# Its own fixture data on purpose (1 weapon, prices matching nothing):
# the proof is that core/ stands up a game from data it has never seen.
stage "smoketest" $GODOT --headless --path "$ENGINE" res://smoketest/SmokeTest.tscn

# ---------- 4. node census (budget < 900) ----------
stage "countnodes" $GODOT --headless --path "$ENGINE" -- --countnodes

# ---------- 5. export (preset "Linux" -> ../builds/GODOT-Linux/GODOT.x86_64) ----------
head2 "export"
if $GODOT --headless --path "$ENGINE" --export-release "Linux" >>"$LOG" 2>&1; then
  BIN="$REPO/builds/GODOT-Linux/GODOT.x86_64"
  if [ -x "$BIN" ]; then
    say "built: $BIN"
    say "bytes: $(stat -c%s "$BIN")"
    say "sha256: $(sha256sum "$BIN" | cut -d' ' -f1)"
    record "export" "PASSED"

    # ---------- 6. clean-dir proof: the export carries its own assets ----------
    CLEAN="$(mktemp -d)"
    cp -r "$REPO/builds/GODOT-Linux/." "$CLEAN/"
    head2 "clean-dir autotest (no access to the source tree)"
    say "\$ (cd $CLEAN && ./GODOT.x86_64 --autotest)"
    if ( cd "$CLEAN" && ./GODOT.x86_64 --autotest ) >>"$LOG" 2>&1; then
      record "clean-dir autotest" "PASSED"
    else
      record "clean-dir autotest" "FAILED"
    fi
    rm -rf "$CLEAN"
    tail -n 25 "$LOG"
  else
    say "export reported success but $BIN is missing"
    record "export" "FAILED (no binary)"
    skip "clean-dir autotest" "export produced no binary"
  fi
else
  say "export failed — most likely the 4.7.2 export templates are not installed"
  say "(editor: Editor > Manage Export Templates; or download them for $WANT_VERSION)"
  record "export" "FAILED (templates?)"
  skip "clean-dir autotest" "no export to run"
fi

# ---------- 7. visual checks (need a display; Xvfb is fine) ----------
if [ -n "${DISPLAY:-}" ] || command -v xvfb-run >/dev/null 2>&1; then
  RUN=(); [ -n "${DISPLAY:-}" ] || RUN=(xvfb-run -a)
  stage "screenshot" "${RUN[@]}" $GODOT --path "$ENGINE" -- --screenshot
  stage "carshot"    "${RUN[@]}" $GODOT --path "$ENGINE" -- --carshot
else
  skip "screenshot" "no DISPLAY and no xvfb-run"
  skip "carshot"    "no DISPLAY and no xvfb-run"
fi

# ---------- SUMMARY ----------
head2 "SUMMARY"
say "commit $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null) | $GODOT | $VER"
FAILED=0
for i in "${!NAMES[@]}"; do
  printf '  %-22s %s\n' "${NAMES[$i]}" "${RESULTS[$i]}" | tee -a "$LOG"
  case "${RESULTS[$i]}" in FAILED*) FAILED=1 ;; esac
done
say ""
say "PASS lines printed, in order:"
grep -nE "AUTOTEST (PASS|FAIL)|SMOKETEST (PASS|FAIL)|PASS:" "$LOG" | tee -a "$LOG" || say "  (none found)"
say ""
say "log: $LOG"
exit $FAILED
