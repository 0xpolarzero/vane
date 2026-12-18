#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

VANE_BIN="${VANE_BIN:-/Applications/Vane.app/Contents/MacOS/Vane}"
IDLE_WARMUP="${IDLE_WARMUP:-15}"
IDLE_SOAK="${IDLE_SOAK:-60}"
ACTIVE_WARMUP="${ACTIVE_WARMUP:-5}"
ACTIVE_DURATION="${ACTIVE_DURATION:-30}"
REPORT_DIR="${REPORT_DIR:-${REPO_ROOT}/build/benchmark-report}"

mkdir -p "${REPORT_DIR}"

LAUNCHED_PIDS=()

cleanup() {
    for pid in "${LAUNCHED_PIDS[@]:-}"; do
        if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
            kill -TERM "${pid}" 2>/dev/null || true
            for _ in 1 2 3 4 5; do
                kill -0 "${pid}" 2>/dev/null || break
                sleep 0.2
            done
            kill -KILL "${pid}" 2>/dev/null || true
        fi
    done
}
trap cleanup EXIT INT TERM

if [[ ! -x "${VANE_BIN}" ]]; then
    echo "error: Vane executable not found or not executable at ${VANE_BIN}" >&2
    echo "hint: run 'make install' first or set VANE_BIN=/path/to/Vane" >&2
    exit 1
fi

# Kernel-exact rusage_info_v6 reader using libSystem.B.dylib (zero third-party deps)
read_rusage_json() {
    local target_pid="$1"
    python3 - "${target_pid}" <<'PY'
import ctypes, json, sys, time

pid = int(sys.argv[1])
lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")

class MachTimebaseInfo(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]

class RUsageInfoV6(ctypes.Structure):
    _fields_ = [
        ("ri_uuid", ctypes.c_uint8 * 16),
        ("ri_user_time", ctypes.c_uint64),
        ("ri_system_time", ctypes.c_uint64),
        ("ri_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_interrupt_wkups", ctypes.c_uint64),
        ("ri_pageins", ctypes.c_uint64),
        ("ri_wired_size", ctypes.c_uint64),
        ("ri_resident_size", ctypes.c_uint64),
        ("ri_phys_footprint", ctypes.c_uint64),
        ("ri_proc_start_abstime", ctypes.c_uint64),
        ("ri_proc_exit_abstime", ctypes.c_uint64),
        ("ri_child_user_time", ctypes.c_uint64),
        ("ri_child_system_time", ctypes.c_uint64),
        ("ri_child_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_child_interrupt_wkups", ctypes.c_uint64),
        ("ri_child_pageins", ctypes.c_uint64),
        ("ri_child_elapsed_abstime", ctypes.c_uint64),
        ("ri_diskio_bytesread", ctypes.c_uint64),
        ("ri_diskio_byteswritten", ctypes.c_uint64),
        ("ri_cpu_time_qos_default", ctypes.c_uint64),
        ("ri_cpu_time_qos_maintenance", ctypes.c_uint64),
        ("ri_cpu_time_qos_background", ctypes.c_uint64),
        ("ri_cpu_time_qos_utility", ctypes.c_uint64),
        ("ri_cpu_time_qos_legacy", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_initiated", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_interactive", ctypes.c_uint64),
        ("ri_billed_system_time", ctypes.c_uint64),
        ("ri_serviced_system_time", ctypes.c_uint64),
        ("ri_logical_writes", ctypes.c_uint64),
        ("ri_lifetime_max_phys_footprint", ctypes.c_uint64),
        ("ri_instructions", ctypes.c_uint64),
        ("ri_cycles", ctypes.c_uint64),
        ("ri_billed_energy", ctypes.c_uint64),
        ("ri_serviced_energy", ctypes.c_uint64),
        ("ri_interval_max_phys_footprint", ctypes.c_uint64),
        ("ri_runnable_time", ctypes.c_uint64),
        ("ri_flags", ctypes.c_uint64),
        ("ri_user_ptime", ctypes.c_uint64),
        ("ri_system_ptime", ctypes.c_uint64),
        ("ri_pinstructions", ctypes.c_uint64),
        ("ri_pcycles", ctypes.c_uint64),
        ("ri_energy_nj", ctypes.c_uint64),
        ("ri_penergy_nj", ctypes.c_uint64),
        ("ri_secure_time_in_system", ctypes.c_uint64),
        ("ri_secure_ptime_in_system", ctypes.c_uint64),
        ("ri_neural_footprint", ctypes.c_uint64),
        ("ri_lifetime_max_neural_footprint", ctypes.c_uint64),
        ("ri_interval_max_neural_footprint", ctypes.c_uint64),
        ("ri_conclave_footprint", ctypes.c_uint64),
        ("ri_page_wait_time_mach", ctypes.c_uint64),
        ("ri_page_cache_hits", ctypes.c_uint64),
        ("ri_reserved", ctypes.c_uint64 * 6),
    ]

tb = MachTimebaseInfo()
lib.mach_timebase_info(ctypes.byref(tb))
info = RUsageInfoV6()
rc = lib.proc_pid_rusage(pid, 6, ctypes.byref(info))
if rc != 0:
    rc = lib.proc_pid_rusage(pid, 4, ctypes.byref(info))
if rc != 0:
    sys.exit(f"proc_pid_rusage failed for pid {pid}: rc={rc}")

ns_per_tick = tb.numer / tb.denom
print(json.dumps({
    "wall_ns": time.monotonic_ns(),
    "user_ns": info.ri_user_time * ns_per_tick,
    "system_ns": info.ri_system_time * ns_per_tick,
    "pkg_idle_wkups": info.ri_pkg_idle_wkups,
    "interrupt_wkups": info.ri_interrupt_wkups,
    "phys_footprint_bytes": info.ri_phys_footprint,
    "max_phys_footprint_bytes": info.ri_lifetime_max_phys_footprint,
    "resident_bytes": info.ri_resident_size,
    "disk_read_bytes": info.ri_diskio_bytesread,
    "disk_written_bytes": info.ri_diskio_byteswritten,
    "logical_writes": info.ri_logical_writes,
    "energy_nj": info.ri_energy_nj,
}))
PY
}

extract_vmmap_footprint_mb() {
    local summary_file="$1"
    python3 - "${summary_file}" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r"Physical footprint:\s+([0-9.]+)([KMG])", text)
if not m:
    print("NaN")
    sys.exit(0)
val, unit = float(m.group(1)), m.group(2)
mult = {"K": 1.0 / 1024.0, "M": 1.0, "G": 1024.0}[unit]
print(f"{val * mult:.2f}")
PY
}

compute_delta_metrics() {
    local start_json="$1"
    local end_json="$2"
    python3 - "${start_json}" "${end_json}" <<'PY'
import json, sys
s = json.loads(sys.argv[1])
e = json.loads(sys.argv[2])
wall_s = max(1e-6, (e["wall_ns"] - s["wall_ns"]) / 1e9)
cpu_ns = (e["user_ns"] - s["user_ns"]) + (e["system_ns"] - s["system_ns"])
cpu_pct = (cpu_ns / (wall_s * 1e9)) * 100.0
pkg_idle_wkup_rate = (e["pkg_idle_wkups"] - s["pkg_idle_wkups"]) / wall_s
intr_wkup_rate = (e["interrupt_wkups"] - s["interrupt_wkups"]) / wall_s
disk_written = e["disk_written_bytes"] - s["disk_written_bytes"]
logical_writes = e["logical_writes"] - s["logical_writes"]
energy_mw = ((e["energy_nj"] - s["energy_nj"]) / 1e9) / wall_s * 1000.0 if e["energy_nj"] >= s["energy_nj"] else 0.0
fp_start_mb = s["phys_footprint_bytes"] / (1024.0 * 1024.0)
fp_end_mb = e["phys_footprint_bytes"] / (1024.0 * 1024.0)
fp_growth_mb = fp_end_mb - fp_start_mb
fp_peak_mb = e["max_phys_footprint_bytes"] / (1024.0 * 1024.0)
print(json.dumps({
    "wall_s": round(wall_s, 2),
    "cpu_pct": round(cpu_pct, 4),
    "pkg_idle_wkups_per_sec": round(pkg_idle_wkup_rate, 3),
    "interrupt_wkups_per_sec": round(intr_wkup_rate, 3),
    "fp_start_mb": round(fp_start_mb, 2),
    "fp_end_mb": round(fp_end_mb, 2),
    "fp_growth_mb": round(fp_growth_mb, 2),
    "fp_peak_mb": round(fp_peak_mb, 2),
    "disk_written_bytes": disk_written,
    "logical_writes": logical_writes,
    "energy_mw": round(energy_mw, 2),
}))
PY
}

echo "=================================================================="
echo " Vane Empirical Performance & Dependency Audit"
echo "=================================================================="
echo "Binary:   ${VANE_BIN}"
echo "Machine:  $(sysctl -n hw.model) ($(sysctl -n machdep.cpu.brand_string))"
echo "macOS:    $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
echo "Reports:  ${REPORT_DIR}"
echo ""

FAILURES=0

# ------------------------------------------------------------------
# 1. Binary & Static Dependency Audit
# ------------------------------------------------------------------
echo "[1/4] Binary & Static Source Audit"
file "${VANE_BIN}"
BIN_BYTES="$(stat -f%z "${VANE_BIN}")"
BIN_KB="$(awk "BEGIN { printf \"%.1f\", ${BIN_BYTES}/1024 }")"
echo "      Binary size: ${BIN_KB} KB"

otool -L "${VANE_BIN}" > "${REPORT_DIR}/otool-L.txt"
if grep -Eqi '(SwiftUI|Combine|WebKit|Electron|/opt/homebrew|/usr/local)' "${REPORT_DIR}/otool-L.txt"; then
    echo "      FAIL: Forbidden linked library found in otool -L!"
    cat "${REPORT_DIR}/otool-L.txt"
    FAILURES=$((FAILURES + 1))
else
    echo "      PASS: Zero SwiftUI / Combine / WebKit / Electron / third-party dylibs"
fi

if [[ -d "${REPO_ROOT}/Sources" ]]; then
    if grep -rnE '(Process\(|NSTask|\bpopen\s*\(|\bsystem\s*\(|import[[:space:]]+SwiftUI|import[[:space:]]+Combine|\bsudo\b)' "${REPO_ROOT}/Sources" > "${REPORT_DIR}/forbidden-grep.txt"; then
        echo "      FAIL: Forbidden API or import detected in Sources/:"
        cat "${REPORT_DIR}/forbidden-grep.txt"
        FAILURES=$((FAILURES + 1))
    else
        echo "      PASS: Zero forbidden subprocess/framework APIs in Sources/"
    fi
fi

# ------------------------------------------------------------------
# 2. Idle Mode Soak (Menu bar visible, popover closed)
# ------------------------------------------------------------------
echo ""
echo "[2/4] Idle Mode Soak (warmup ${IDLE_WARMUP}s, measure ${IDLE_SOAK}s)"
"${VANE_BIN}" >/dev/null 2>"${REPORT_DIR}/idle-stderr.log" &
IDLE_PID=$!
LAUNCHED_PIDS+=("${IDLE_PID}")

sleep "${IDLE_WARMUP}"
if ! kill -0 "${IDLE_PID}" 2>/dev/null; then
    echo "      FAIL: Vane exited unexpectedly during idle warmup!" >&2
    cat "${REPORT_DIR}/idle-stderr.log" >&2 || true
    exit 1
fi

IDLE_START_JSON="$(read_rusage_json "${IDLE_PID}")"
vmmap --summary "${IDLE_PID}" > "${REPORT_DIR}/idle-vmmap-start.txt" 2>&1 || true
IDLE_VMMAP_START_MB="$(extract_vmmap_footprint_mb "${REPORT_DIR}/idle-vmmap-start.txt")"
ps -o pid,%cpu,cputime,rss -p "${IDLE_PID}" > "${REPORT_DIR}/idle-ps-start.txt"

TOP_INTERVAL=5
TOP_SAMPLES=$(( (IDLE_SOAK / TOP_INTERVAL) + 1 ))
if [[ "${TOP_SAMPLES}" -lt 2 ]]; then TOP_SAMPLES=2; fi

top -l "${TOP_SAMPLES}" -s "${TOP_INTERVAL}" -stats pid,cpu,idlew,mem,rprvt,purg,time,threads -pid "${IDLE_PID}" \
    > "${REPORT_DIR}/idle-top.txt" 2>&1

IDLE_END_JSON="$(read_rusage_json "${IDLE_PID}")"
vmmap --summary "${IDLE_PID}" > "${REPORT_DIR}/idle-vmmap-end.txt" 2>&1 || true
IDLE_VMMAP_END_MB="$(extract_vmmap_footprint_mb "${REPORT_DIR}/idle-vmmap-end.txt")"
ps -o pid,%cpu,cputime,rss -p "${IDLE_PID}" > "${REPORT_DIR}/idle-ps-end.txt"

# Open writable files & subprocess checks
lsof -p "${IDLE_PID}" > "${REPORT_DIR}/idle-lsof.txt" 2>&1 || true
WRITABLE_FILES="$(awk '$5 == "REG" && $4 ~ /[wu]$/ { print }' "${REPORT_DIR}/idle-lsof.txt" || true)"
CHILD_PIDS="$(pgrep -P "${IDLE_PID}" || true)"
CHILD_COUNT=0
if [[ -n "${CHILD_PIDS}" ]]; then
    CHILD_COUNT="$(echo "${CHILD_PIDS}" | wc -l | tr -d ' ')"
fi

# Capture 10s stack sample & leak check
sample "${IDLE_PID}" 10 -file "${REPORT_DIR}/idle-sample.txt" >/dev/null 2>&1 || true
leaks "${IDLE_PID}" > "${REPORT_DIR}/idle-leaks.txt" 2>&1 || true

# Check GPU / Metal / IOSurface presence in vmmap
IDLE_METAL_REGIONS="$(grep -Ec '(IOAccelerator|IOSurface|Metal)' "${REPORT_DIR}/idle-vmmap-end.txt" || true)"

IDLE_DELTA_JSON="$(compute_delta_metrics "${IDLE_START_JSON}" "${IDLE_END_JSON}")"
echo "${IDLE_DELTA_JSON}" > "${REPORT_DIR}/idle-metrics.json"

# Stop idle instance cleanly before Active test
kill -TERM "${IDLE_PID}" 2>/dev/null || true
sleep 1
kill -KILL "${IDLE_PID}" 2>/dev/null || true

# ------------------------------------------------------------------
# 3. Active Mode Benchmark (--open-panel at 1 Hz)
# ------------------------------------------------------------------
echo ""
echo "[3/4] Active Mode Benchmark (--open-panel, warmup ${ACTIVE_WARMUP}s, measure ${ACTIVE_DURATION}s)"
"${VANE_BIN}" --open-panel >/dev/null 2>"${REPORT_DIR}/active-stderr.log" &
ACTIVE_PID=$!
LAUNCHED_PIDS+=("${ACTIVE_PID}")

sleep "${ACTIVE_WARMUP}"
if ! kill -0 "${ACTIVE_PID}" 2>/dev/null; then
    echo "      FAIL: Vane exited unexpectedly during active warmup!" >&2
    cat "${REPORT_DIR}/active-stderr.log" >&2 || true
    exit 1
fi

ACTIVE_START_JSON="$(read_rusage_json "${ACTIVE_PID}")"
ACTIVE_TOP_SAMPLES=$(( (ACTIVE_DURATION / TOP_INTERVAL) + 1 ))
if [[ "${ACTIVE_TOP_SAMPLES}" -lt 2 ]]; then ACTIVE_TOP_SAMPLES=2; fi

top -l "${ACTIVE_TOP_SAMPLES}" -s "${TOP_INTERVAL}" -stats pid,cpu,idlew,mem,rprvt,purg,time,threads -pid "${ACTIVE_PID}" \
    > "${REPORT_DIR}/active-top.txt" 2>&1

ACTIVE_END_JSON="$(read_rusage_json "${ACTIVE_PID}")"
vmmap --summary "${ACTIVE_PID}" > "${REPORT_DIR}/active-vmmap.txt" 2>&1 || true
ACTIVE_VMMAP_MB="$(extract_vmmap_footprint_mb "${REPORT_DIR}/active-vmmap.txt")"
ps -o pid,%cpu,cputime,rss -p "${ACTIVE_PID}" > "${REPORT_DIR}/active-ps.txt"
ACTIVE_CHILD_PIDS="$(pgrep -P "${ACTIVE_PID}" || true)"
ACTIVE_CHILD_COUNT=0
if [[ -n "${ACTIVE_CHILD_PIDS}" ]]; then
    ACTIVE_CHILD_COUNT="$(echo "${ACTIVE_CHILD_PIDS}" | wc -l | tr -d ' ')"
fi

ACTIVE_DELTA_JSON="$(compute_delta_metrics "${ACTIVE_START_JSON}" "${ACTIVE_END_JSON}")"
echo "${ACTIVE_DELTA_JSON}" > "${REPORT_DIR}/active-metrics.json"

kill -TERM "${ACTIVE_PID}" 2>/dev/null || true
sleep 1
kill -KILL "${ACTIVE_PID}" 2>/dev/null || true

# ------------------------------------------------------------------
# 4. Summary & Budget Gate Evaluation
# ------------------------------------------------------------------
echo ""
echo "[4/4] Hard Budget Evaluation"

python3 - "${IDLE_DELTA_JSON}" "${ACTIVE_DELTA_JSON}" "${IDLE_VMMAP_START_MB}" "${IDLE_VMMAP_END_MB}" "${ACTIVE_VMMAP_MB}" "${CHILD_COUNT}" "${ACTIVE_CHILD_COUNT}" "${WRITABLE_FILES}" "${IDLE_METAL_REGIONS}" "${FAILURES}" <<'PY'
import json, sys

idle = json.loads(sys.argv[1])
active = json.loads(sys.argv[2])
idle_vmmap_start = sys.argv[3]
idle_vmmap_end = sys.argv[4]
active_vmmap = sys.argv[5]
idle_children = int(sys.argv[6])
active_children = int(sys.argv[7])
writable_files = [l for l in sys.argv[8].splitlines() if l.strip()]
idle_metal_regions = int(sys.argv[9])
prior_failures = int(sys.argv[10])

checks = [
    ("Idle Avg CPU", f"{idle['cpu_pct']:.3f}%", "< 0.10% (goal <= 0.05%)", idle["cpu_pct"] < 0.10),
    ("Idle Physical Footprint (rusage)", f"{idle['fp_end_mb']:.2f} MB (vmmap {idle_vmmap_end} MB)", "< 15.0 MB (cap 20 MB)", idle["fp_end_mb"] < 15.0),
    ("Idle Footprint Growth", f"{idle['fp_growth_mb']:+.2f} MB over {idle['wall_s']:.0f}s", "<= 0.50 MB", idle["fp_growth_mb"] <= 0.50),
    ("Idle Pkg Wakeups/sec", f"{idle['pkg_idle_wkups_per_sec']:.3f}/s (intr {idle['interrupt_wkups_per_sec']:.3f}/s)", "<= 1.0/s", idle["pkg_idle_wkups_per_sec"] <= 1.0),
    ("Idle Disk Writes", f"{idle['disk_written_bytes']} B (logical {idle['logical_writes']} B)", "0 B", idle["disk_written_bytes"] == 0 and idle["logical_writes"] == 0),
    ("Idle Open Writable Files", f"{len(writable_files)}", "0", len(writable_files) == 0),
    ("Subprocesses (Idle / Active)", f"{idle_children} / {active_children}", "0 / 0", idle_children == 0 and active_children == 0),
    ("Active Avg CPU (--open-panel)", f"{active['cpu_pct']:.3f}%", "< 1.00%", active["cpu_pct"] < 1.00),
    ("Active Physical Footprint", f"{active['fp_end_mb']:.2f} MB (vmmap {active_vmmap} MB)", "< 35.0 MB", active["fp_end_mb"] < 35.0),
]

print(f"{'Metric':<34} | {'Measured':<34} | {'Budget':<24} | Result")
print("-" * 106)
failures = prior_failures
for name, measured, budget, passed in checks:
    status = "PASS" if passed else "FAIL"
    if not passed:
        failures += 1
    print(f"{name:<34} | {measured:<34} | {budget:<24} | {status}")

print("-" * 106)
print(f"Extra telemetry: Idle energy = {idle['energy_mw']:.2f} mW | Active energy = {active['energy_mw']:.2f} mW | Idle Metal/IOAccel vmmap lines = {idle_metal_regions}")
if writable_files:
    print("Open writable files detected:")
    for line in writable_files:
        print("  ", line)

sys.exit(0 if failures == 0 else 1)
PY
