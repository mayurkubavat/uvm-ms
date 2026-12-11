#!/usr/bin/env bash
# =============================================================================
# tests/run_tests.sh — End-to-end UVM-MS 1.0 Conformance Test Suite
#
# Runs:
#   1. SV/VAMS static checks (`svlang check`) for `uvm_ms_pkg.sv`,
#      `uvm_ms_includes.svh`, `uvm_ms_includes.vamsh`, standalone proxy,
#      strict Verilog-AMS §6.8 upscoping, SV<->VAMS/RNM bridge, and abstract
#      class negative test (`AMS1666_1-10`).
#   2. SV/VAMS live simulations (`svpp`) for standalone `uvm_ms_proxy`
#      (M9 m=3,c=0,a=0), strict Verilog-AMS §6.8 upward OOMR
#      (`test_uvm_ms_vams_upscope_check.sv`), and SV<->VAMS/RNM bridge
#      (M9 m=3,c=3,a=0), plus abstract class negative check.
#   3. Live Accellera UVM-SystemC + CRAVE + FC4SC C++ mixed-signal testbench
#      via out-of-source CMake + CTest (`UVM-10-UVMSC-CRAVE-FC4SC`).
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

SVLANG_BIN="${SVLANG_BIN:-/Users/mkubavat/Silicon/git/svlang/target/release/svlang}"
if [[ ! -x "${SVLANG_BIN}" && -x "/Users/mkubavat/Silicon/git/svlang/target/debug/svlang" ]]; then
  SVLANG_BIN="/Users/mkubavat/Silicon/git/svlang/target/debug/svlang"
fi
if [[ -z "${SVPP_BIN:-}" ]]; then
  if [[ -x "/Users/mkubavat/Silicon/git/svpp/out/build/release/apps/svpp/svpp" ]]; then
    SVPP_BIN="/Users/mkubavat/Silicon/git/svpp/out/build/release/apps/svpp/svpp"
  else
    SVPP_BIN="$(command -v svpp || echo /Users/mkubavat/.local/bin/svpp)"
  fi
fi

UVM_CORE_DIR="${UVM_CORE_DIR:-/Users/mkubavat/Tools/uvm-core/src}"
UVM_SVPP_DIR="${UVM_SVPP_DIR:-/Users/mkubavat/Silicon/git/svpp/share/uvm}"
BUILD_DIR="${UVM_MS_BUILD_DIR:-/tmp/build-uvm-ms}"
ACCELLERA_ROOT="${ACCELLERA_ROOT:-${HOME}/.local/opt/accellera}"

PASS_COUNT=0

run_expect_fail() {
  local label="$1"
  shift
  echo "--- [NEG] ${label} ---"
  local out
  if out="$("$@" 2>&1)"; then
    echo "FAIL: expected non-zero exit for ${label}, but command succeeded!"
    echo "${out}"
    exit 1
  fi
  echo "${out}" | head -n 6
  echo "OK (rejected as expected): ${label}"
  PASS_COUNT=$((PASS_COUNT + 1))
}

echo "============================================================"
echo " UVM-MS 1.0 Conformance Runner"
echo "   ROOT_DIR       = ${ROOT_DIR}"
echo "   SVLANG_BIN     = ${SVLANG_BIN}"
echo "   SVPP_BIN       = ${SVPP_BIN}"
echo "   BUILD_DIR      = ${BUILD_DIR}"
echo "   ACCELLERA_ROOT = ${ACCELLERA_ROOT}"
echo "============================================================"

if [[ ! -x "${SVPP_BIN}" ]]; then
  echo "ERROR: svpp binary not found at ${SVPP_BIN}" >&2
  exit 1
fi
if [[ ! -f "${UVM_SVPP_DIR}/uvm_pkg.sv" ]]; then
  echo "ERROR: UVM library for svpp not found at ${UVM_SVPP_DIR}/uvm_pkg.sv" >&2
  exit 1
fi

# -----------------------------------------------------------------------------
# 1. svlang IEEE 1800-2023 static conformance checks (when svlang is available)
# -----------------------------------------------------------------------------
if [[ -x "${SVLANG_BIN}" && -f "${UVM_CORE_DIR}/uvm_pkg.sv" ]]; then
  for sv_file in \
    "tests/sv/test_uvm_ms_proxy.sv" \
    "tests/sv/test_uvm_ms_vams_upscope_check.sv" \
    "tests/sv/test_uvm_ms_vams_bridge.sv"; do
    echo "--- [svlang check] ${sv_file} ---"
    "${SVLANG_BIN}" check \
      "+incdir+${UVM_CORE_DIR}" \
      "+incdir+${ROOT_DIR}" \
      "+define+UVM_NO_DPI" \
      "${UVM_CORE_DIR}/uvm_pkg.sv" \
      "${ROOT_DIR}/uvm_ms_pkg.sv" \
      "${ROOT_DIR}/${sv_file}"
    PASS_COUNT=$((PASS_COUNT + 1))
  done

  run_expect_fail "svlang check tests/sv/test_uvm_ms_proxy_abstract_neg.sv" \
    "${SVLANG_BIN}" check \
      "+incdir+${UVM_CORE_DIR}" \
      "+incdir+${ROOT_DIR}" \
      "+define+UVM_NO_DPI" \
      "${UVM_CORE_DIR}/uvm_pkg.sv" \
      "${ROOT_DIR}/uvm_ms_pkg.sv" \
      "${ROOT_DIR}/tests/sv/test_uvm_ms_proxy_abstract_neg.sv"
else
  echo "ERROR: svlang (${SVLANG_BIN}) or uvm-core (${UVM_CORE_DIR}) missing" >&2
  exit 1
fi

# -----------------------------------------------------------------------------
# 2. svpp live simulations for AMS1666_1-10 & M9 (m=3, c in {0,3}, a=0)
# -----------------------------------------------------------------------------
run_svpp_sim() {
  local sv_file="$1"
  local expected_marker="$2"
  echo "--- [svpp sim] ${sv_file} ---"
  local sim_out
  sim_out="$("${SVPP_BIN}" \
    -I "${UVM_SVPP_DIR}" \
    -I "${ROOT_DIR}" \
    -D UVM_HDL_NO_DPI=1 \
    -D UVM_REGEX_NO_DPI=1 \
    +UVM_NO_RELNOTES \
    "${UVM_SVPP_DIR}/uvm_pkg.sv" \
    "${ROOT_DIR}/uvm_ms_pkg.sv" \
    "${ROOT_DIR}/${sv_file}" 2>&1)"
  echo "${sim_out}"
  if ! grep -q "${expected_marker}" <<< "${sim_out}"; then
    echo "FAIL: missing expected marker '${expected_marker}' in ${sv_file} output" >&2
    exit 1
  fi
  PASS_COUNT=$((PASS_COUNT + 1))
}

run_svpp_sim "tests/sv/test_uvm_ms_proxy.sv" "PASS: test_uvm_ms_proxy"
run_svpp_sim "tests/sv/test_uvm_ms_vams_upscope_check.sv" "PASS: test_uvm_ms_vams_upscope_check"
run_svpp_sim "tests/sv/test_uvm_ms_vams_bridge.sv" "PASS: test_uvm_ms_vams_bridge"

run_expect_fail "svpp compile tests/sv/test_uvm_ms_proxy_abstract_neg.sv" \
  "${SVPP_BIN}" \
    -I "${UVM_SVPP_DIR}" \
    -I "${ROOT_DIR}" \
    -D UVM_HDL_NO_DPI=1 \
    -D UVM_REGEX_NO_DPI=1 \
    "${UVM_SVPP_DIR}/uvm_pkg.sv" \
    "${ROOT_DIR}/uvm_ms_pkg.sv" \
    "${ROOT_DIR}/tests/sv/test_uvm_ms_proxy_abstract_neg.sv"

# -----------------------------------------------------------------------------
# 3. C++ Live Accellera UVM-SystemC + CRAVE + FC4SC mixed-signal CTest
# -----------------------------------------------------------------------------
echo "--- [cmake + ctest] UVM-SystemC + CRAVE + FC4SC ---"
cmake -S "${ROOT_DIR}" -B "${BUILD_DIR}" -DACCELLERA_ROOT="${ACCELLERA_ROOT}"
cmake --build "${BUILD_DIR}" -j 4
ctest --test-dir "${BUILD_DIR}" --output-on-failure -V
PASS_COUNT=$((PASS_COUNT + 1))

echo "============================================================"
echo " ALL UVM-MS CONFORMANCE CHECKS PASSED (${PASS_COUNT}/9)"
echo "============================================================"
