#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# Runs what mayhem/build.sh built in build/test (upstream's normal flags):
#  1. cavacore_test — upstream's cavacore known-answer test: feeds 200 Hz / 2000 Hz sines and checks
#     the bar output against a blueprint; must print "matching blueprint" and exit 0.
#  2-3. the cava CLI on upstream's own headless test configs (example_files/test_configs):
#     fifo_zero_test (/dev/zero in → every bar must be 0) and non_zero_test (/dev/urandom in → some bar
#     must be > 0), raw ascii output, draw_and_quit = 60 frames. We additionally assert the raw output
#     itself: 60 frames of `;`-separated integers, all zero / not all zero respectively.
T="$SRC/build/test"
for b in "$T/cavacore_test" "$T/cava"; do
  [ -x "$b" ] || { echo "missing $b — build.sh did not build the suite" >&2; emit_ctrf "cava-tests" 0 1; exit 1; }
done

scratch=$(mktemp -d "${TMPDIR:-/tmp}/cava-test.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
export XDG_CONFIG_HOME="$scratch/xdg"
mkdir -p "$XDG_CONFIG_HOME"
pass=0 fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

out=$("$T/cavacore_test" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qx "matching blueprint" <<<"$out"; then ok cavacore_blueprint; else bad cavacore_blueprint; echo "$out" | tail -8; fi

# run_cli <config> <expect: zero|nonzero>
run_cli() {
  local cfg="$1" expect="$2" name
  name=$(basename "$cfg")
  timeout 120 "$T/cava" -p "$cfg" > "$scratch/$name.out" 2> "$scratch/$name.err" </dev/null
  local rc=$?
  # frames: lines made only of digits and ';' with at least one value (the title escape is not one)
  local frames nonzero
  frames=$(grep -aEc '^[0-9]+(;[0-9]+)*;?$' "$scratch/$name.out")
  nonzero=$(grep -aE '^[0-9]+(;[0-9]+)*;?$' "$scratch/$name.out" | tr ';' '\n' | grep -cvE '^0*$')
  if [ $rc -ne 0 ] || [ "$frames" -ne 60 ]; then
    bad "$name (rc=$rc frames=$frames)"; tail -5 "$scratch/$name.err"; return
  fi
  if [ "$expect" = zero ] && [ "$nonzero" -eq 0 ]; then ok "$name"
  elif [ "$expect" = nonzero ] && [ "$nonzero" -gt 0 ]; then ok "$name"
  else bad "$name (expect=$expect nonzero_values=$nonzero)"; fi
}
run_cli "$SRC/example_files/test_configs/fifo_zero_test" zero
run_cli "$SRC/example_files/test_configs/non_zero_test" nonzero

emit_ctrf "cava-tests" "$pass" "$fail" 0
