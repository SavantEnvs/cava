#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

BUILD="$SRC/build"            # build/* is gitignored upstream, so `git clean -ffdX` removes it
FUZZ_OBJ="$BUILD/fuzz"
TEST_DIR="$BUILD/test"
mkdir -p "$FUZZ_OBJ" "$TEST_DIR"

INIPARSER_CFLAGS="-I/usr/include/iniparser"
# The same preprocessor defines Makefile.am gives cava's sources (no optional audio/display backend).
CAVA_DEFS=(-DPACKAGE='"cava"' -DVERSION='"mayhem"' -D_POSIX_SOURCE -D_POSIX_C_SOURCE=200809L -D_XOPEN_SOURCE_EXTENDED)

# 1) Sanitized + coverage-instrumented project objects for the harnesses. Compiled from $SRC so
#    config.c's INCTXT (.incbin) paths (example_files/config, output/shaders/*, output/themes/*)
#    resolve exactly as in upstream's own build.
FUZZ_CFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link -O1"
# shellcheck disable=SC2086
$CC $FUZZ_CFLAGS -std=c99 -I"$SRC" -c cavacore.c -o "$FUZZ_OBJ/cavacore.o"
# shellcheck disable=SC2086
$CC $FUZZ_CFLAGS -std=c99 "${CAVA_DEFS[@]}" $INIPARSER_CFLAGS -I"$SRC" -c config.c -o "$FUZZ_OBJ/config.o"
# shellcheck disable=SC2086
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.c -o "$FUZZ_OBJ/lsan_off.o"

# 2) Harnesses: libFuzzer binary + run-once standalone reproducer each.
build_harness() {
  local name="$1"; shift
  # shellcheck disable=SC2086
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link -I"$SRC" $INIPARSER_CFLAGS \
      -c "mayhem/$name.c" -o "$FUZZ_OBJ/$name.o"
  # shellcheck disable=SC2086
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$FUZZ_OBJ/$name.o" "$@" \
      "$FUZZ_OBJ/lsan_off.o" -o "/mayhem/$name"
  # shellcheck disable=SC2086
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$FUZZ_OBJ/standalone_main.o"
  # shellcheck disable=SC2086
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS "$FUZZ_OBJ/standalone_main.o" "$FUZZ_OBJ/$name.o" "$@" \
      "$FUZZ_OBJ/lsan_off.o" -o "/mayhem/$name-standalone"
}
build_harness fuzz_cavacore "$FUZZ_OBJ/cavacore.o" -lfftw3 -lm
build_harness fuzz_config "$FUZZ_OBJ/config.o" -liniparser -lm

# 3) The functional suite, with upstream's NORMAL flags (no sanitizers):
#    - the cava CLI, via upstream's autotools build (out of tree, every optional backend off), run by
#      test.sh against upstream's own example_files/test_configs (fifo zero / non-zero tests);
#    - cavacore_test, upstream's cavacore known-answer test ("matching blueprint").
git describe --always --tags --dirty > version 2>/dev/null || echo 1.0.0 > version
[ -x configure ] || autoreconf -fi
(
  cd "$TEST_DIR"
  unset CFLAGS LDFLAGS CPPFLAGS
  [ -f Makefile ] || "$SRC/configure" CC="$CC" CFLAGS="-O2 $COVERAGE_FLAGS" LDFLAGS="$COVERAGE_FLAGS" \
      --disable-input-alsa --disable-input-pipewire --disable-input-pulse \
      --disable-input-portaudio --disable-input-sndio --disable-input-oss --disable-input-jack \
      --disable-input-coreaudio --disable-input-coreaudio-tap \
      --disable-output-ncurses --disable-output-sdl --disable-output-sdl-glsl --disable-cava-font
  make -j"$MAYHEM_JOBS" cava
)
# shellcheck disable=SC2086
$CC -O2 $COVERAGE_FLAGS -w -I"$SRC" cavacore_test.c cavacore.c -lfftw3 -lm -o "$TEST_DIR/cavacore_test"

echo "build.sh: built /mayhem/fuzz_cavacore /mayhem/fuzz_config (+ -standalone), $TEST_DIR/{cava,cavacore_test}"
