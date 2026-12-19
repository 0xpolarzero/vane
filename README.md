# Vane

**A native, obsessively optimized macOS system monitor engineered for near-zero idle overhead.**

Vane is built in 100% pure **Swift + C + AppKit + CoreGraphics + CoreText + Mach / IOKit / SMC / IOHID** — with **zero SwiftUI, zero Combine, zero WebView/Electron, zero third-party dependencies, zero subprocesses, and zero privileged helpers (`sudo`)**.

It lives quietly in your macOS menu bar as a Dock-less agent (`LSUIElement = true`) consuming **0.014% CPU**, **14.2 MB** physical memory, **0.016 idle wakeups/sec**, **0.26 mW** power, and **0 B** disk writes — and expands on click into a crisp, native Dark & Light Mode dashboard with a detachable floating HUD window.

---

## Measured Release Benchmarks

Measured empirically via `make benchmark` (`Scripts/benchmark.sh`) against the stripped `arm64` Release bundle `/Applications/Vane.app/Contents/MacOS/Vane` on **Apple M4 Max** (`Mac16,5`, 12P+4E cores, 40-core GPU, 64 GB Unified Memory, macOS `27.2.1`):

| Metric | Measured (Release) | Budget | Status |
|---|---:|---:|:---:|
| **Stripped Binary Size (`arm64`)** | **1,114.9 KB** (1.09 MB) | Native Mach-O | PASS |
| **Forbidden Frameworks / Subprocesses** | **0** (`otool -L` + static audit) | 0 | PASS |
| **Idle Avg CPU** (menu bar visible, popover closed, 60s soak) | **0.014%** | `< 0.10%` (goal `<= 0.05%`) | PASS |
| **Idle Physical Footprint** (`rusage` / `vmmap`) | **14.22 MB** / **14.20 MB** | `< 15.0 MB` (cap `20 MB`) | PASS |
| **Idle Footprint Growth** (soak stability) | **-0.08 MB** (62s) · **+0.00 MB** (93s t=30..123s) | `<= 0.50 MB` | PASS |
| **Idle Wakeups/sec** (`pkg_idle` / `interrupt`) | **0.016/s** / **0.354/s** | `<= 1.0/sec` | PASS |
| **Idle Energy Draw** (`rusage_info_v6`) | **0.26 mW** | Minimal | PASS |
| **Idle Disk Writes & Open Writable FDs** | **0 B** physical / **0 B** logical · **0** FDs | `0 B` / `0` | PASS |
| **Subprocesses** (Idle / Active) | **0** / **0** | `0` / `0` | PASS |
| **Memory Leaks** (`leaks`) | **0 leaks** (0 leaked bytes) | 0 | PASS |
| **Active Avg CPU** (`--open-panel`, 1 Hz Overview) | **0.826%** | `< 1.00%` | PASS |
| **Active Physical Footprint** (`rusage` / `vmmap`) | **30.03 MB** / **31.60 MB** | `< 35.0 MB` | PASS |
| **Telemetry Hot Path** (`Release -O`) | `.cpuSummary`: **1.17 µs** · idle `[.cpuSummary, .memory]`: **3.45 µs** · throttled `.overviewDashboard`: **108.6 µs** | `< 100 µs` / `< 250 µs` | PASS |

---

## Architecture

Vane is structured into five cleanly separated SwiftPM modules (`Package.swift`, Swift 6.0, macOS 14+):

```
Sources/
├── CVaneTelemetry/   # C collectors: Mach CPU/VM, IOKit GPU/Disk/Battery, AppleSMC, IOHID thermals, libproc
├── VaneCore/         # Sendable models, fixed-capacity RingBuffer<Float>, MetricMask, TelemetryEngine, VaneSettings
├── VaneUI/           # Pure AppKit + CoreGraphics/CoreText dashboard (Overview, Processes, Sensors, Settings)
├── VaneRuntime/      # Zero-work RuntimeStateMachine, CoalescedTimer, MenuBarBitmapRenderer, SleepObserver, LoginItem, RunawayMonitor
└── VaneApp/          # Pure AppKit .accessory entry point & CLI QA flags
```

### Zero-Work Adaptive State Machine

Vane runs **one single coalesced `DispatchSourceTimer`** on a serial `.utility` queue (`autoreleaseFrequency: .workItem`) driven by `RuntimeStateMachine`:

| State | Timer Cadence & Leeway | Telemetry Collected (`MetricMask`) |
|---|---|---|
| **`.sleeping`** (display off / system sleep / session resigned; ignores Dark Wake / Power Nap) | **Suspended** (`0.00%` CPU, `0` wakeups/sec) | None (`[]`). Resets delta baselines on wake so no post-wake spikes occur. |
| **`.menubarOnly`** (popover closed & unpinned) | `3s` default (`2s`/`3s`/`5s`) + `500ms` leeway (fully suspended if all modules & runaway alert are off) | **Strictly** the bitmask required by enabled menu bar items (default: `[.cpuSummary, .memory]` only). Never touches per-core CPU, processes, Bluetooth, disk space, CoreWLAN, or IOHID. |
| **`.panelOpen(.overview)`** | `1s` default (`1s`/`2s`/`3s`) + `100ms` leeway | Dashboard metrics + fast 6-key SMC thermal summary (3s throttle) + throttled `CoreWLAN` (10s) & Bluetooth (15s). Never initializes `IOHIDEventSystemClient` or scans processes. |
| **`.panelOpen(.processes)`** | Active cadence | `libproc` process snapshot + minimal menu bar summary. |
| **`.panelOpen(.sensors)`** | Active cadence | Full SMC + `IOHIDEventSystemClient` sensor sweep (~60+ live sensors) + fans + battery. Leaving `.sensors` or closing the panel destroys `hidThermalCtx` immediately. |
| **`.panelOpen(.settings)`** | Active cadence | Enabled menu bar items only. |

### Key Low-Overhead Engineering Choices

- **Custom Bitmap Menu Bar Renderer**: Instead of mutating `NSStatusBarButton.attributedTitle` on a `variableLength` status item (which triggers macOS `CoreAutoLayout`, `FBSScene` XPC, and delayed `_redrawReplicantSnapshot` timers on every tick), Vane uses hysteresis-bucketed fixed `statusItem.length` and renders directly into a single reusable `CGContext` with a pre-cached ASCII/symbol `CTFont` glyph table -> `CALayer.contents` with strict dirty-checking on the background queue. Identical ticks never touch `DispatchQueue.main`.
- **Zero-Allocation Hot Paths**: Fixed-capacity `RingBuffer<Float>` history buffers (60 samples), pre-allocated C/Swift scratch buffers for `proc_listallpids`, `host_processor_info`, SMC, and IOHID reads, and cached `io_service_t` / `io_connect_t` handles.
- **Full Panel Teardown**: Closing an unpinned popover destroys the entire `VanePanelController` view hierarchy and calls `TelemetryEngine.releaseTransientBuffers()`, releasing transient process delta maps, sensor caches, and `IOHIDEventSystemClient` back to the ~14 MB idle baseline.
- **8-Bit sRGB Backing Stores & Cached CoreText**: Dashboard windows enforce `colorSpace = .sRGB` and `.RGBA8Uint` backing layers (avoiding 64-bit `RGBA16F` XDR backing stores and per-pixel `vImage` color conversions), with `wantsUpdateLayer = true` container views, `FixedMetricLabel` layout suppression, and cached `CTLine` vector chart overlays.

---

## Direct In-Process Telemetry

Every metric is collected directly in-process via macOS kernel/system APIs (never spawning `top`, `ps`, `ioreg`, `powermetrics`, `df`, or `netstat`):

- **CPU & Apple Silicon Topology**: Dynamic P-core / E-core detection via `IOPlatformDevice` `"cluster-type"` + `sysctl`; fast aggregate `host_statistics64(HOST_CPU_LOAD_INFO)` (~1.2 µs) and per-core `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` with `vm_deallocate`, load averages (`getloadavg`), and `ProcessInfo.thermalState`.
- **GPU**: Cached `IOAccelerator` `io_service_t` targeted `PerformanceStatistics` read (Device, Renderer, Tiler utilization %, Allocated & In-Use VRAM, core count).
- **Memory**: `host_statistics64(HOST_VM_INFO64)` (App, Wired, Compressed, Cached, Free), `sysctl("vm.swapusage")`, `kern.memorystatus_vm_pressure_level`, and kernel-pushed `DispatchSourceMemoryPressure`.
- **Storage**: `statfs("/")` + 30s-throttled `volumeAvailableCapacityForImportantUsage` (Used, Purgeable, Available), live Read/Write MB/s & IOPS via cached `IOBlockStorageDriver`, and SSD NAND temperature.
- **Network**: `getifaddrs` (`AF_LINK` throughput & session totals, `AF_INET` local IP, primary interface + `utun` VPN/Tailscale detection) + 10s-throttled `CoreWLAN` RSSI & link speed (no Location Services prompt).
- **Fans & Thermals**: Cached `AppleSMC` `io_connect_t` (`flt`/`fpe2`/`ui8`/`sp78` decoding, cached constant `F*Mn`/`F*Mx`, graceful passive-cooling fallback on fanless Macs) + 6-key SMC summary fast path on Overview + full ~60-sensor `IOHIDEventSystemClient` (`0xff00`/usage `5`) & SMC sweep on the Sensors tab.
- **Battery & Power**: Cached `AppleSmartBattery` — charge %, AC/Charging/Discharging/**80% Hold** (`NotChargingReason`), live system power draw (W), adapter wattage, health %, cycle count, battery temperature, and time remaining.
- **Bluetooth Peripherals**: Lazy IORegistry scan (15s throttle, Overview only) reporting connected HID/Bluetooth peripheral battery percentages.
- **Processes**: On-demand `proc_listallpids` + `proc_pidinfo(PROC_PIDTASKINFO)` + `proc_pid_rusage(RUSAGE_INFO_V4)` (`ri_phys_footprint`) + delta CPU % + cumulative CPU time. Safe user-owned Quit (`SIGTERM`) and confirmed Force Quit (`SIGKILL`) enforce `uid == getuid()` and self-protection.

---

## Features & Controls

- **Four Native Dashboard Tabs**:
  - **Overview**: 2-column live telemetry grid (CPU + P/E core cluster bars + sparkline, GPU + sparkline, Memory segmented bar, Storage segmented bar + live I/O + SSD temp, Network dual-series sparkline + VPN/Wi-Fi info, Fans & Thermals, Battery & Power strip, Bluetooth strip).
  - **Processes**: Live search/filter, sort by **CPU %**, **Memory**, or **CPU Time**, and inline **Quit** / **Force Quit** for user-owned processes.
  - **Sensors**: All detected SMC fans (current, target, min, max RPM) and categorized live thermal sensors (CPU, GPU, SoC, Storage, Battery/Power, Other).
  - **Settings**: Toggleable menu bar modules (CPU %, GPU %, Memory GB/%, Temp °C, Fan RPM, Network ↓/↑, Battery %), 3 menu bar styles (*Minimal*, *Compact Text*, *Micro-Bars*), panel & idle cadence pickers, opt-in zero-cost-gated **Runaway Process Alert** (default off), and native **Launch at Login** (`SMAppService.mainApp`).
- **Attached Popover + Detachable Floating HUD**: Click the menu bar item to open the attached `NSPopover`, or click the **Pin** button to detach into an always-on-top draggable floating `NSPanel` across all Spaces. Right-click the menu bar item for a lightweight context menu.
- **Full Dark & Light Mode Adaptation**: Native vibrancy and semantic color tokens adapt instantaneously to macOS appearance changes.

### Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘1` – `⌘4` | Switch between Overview, Processes, Sensors, and Settings |
| `⌘,` | Open Settings tab |
| `Esc` | Close unpinned popover |
| `⌘Q` | Quit Vane |

---

## Build, Install & Verification

Requires **macOS 14+** and **Xcode / Swift 6.0+** on Apple Silicon (`arm64`).

```bash
# Run full unit test suite (VaneCoreTests + VaneRuntimeTests)
make test

# Build stripped arm64 Release bundle (build/Vane.app) and install to /Applications/Vane.app
make install

# Launch installed app
open /Applications/Vane.app

# Run automated empirical Release performance & dependency audit
make benchmark
```

### Other `Makefile` Targets

- `make build` — Debug SwiftPM build
- `make release` — Optimized `arm64` WMO Release binary (`-O -whole-module-optimization`)
- `make icon` — Regenerate `Resources/AppIcon.icns` via `Scripts/generate-icon.swift`
- `make app` — Build, strip (`strip -x`), assemble, ad-hoc sign, and verify `build/Vane.app`
- `make clean` — Remove `.build/` and `build/`

### CLI Diagnostic & QA Flags

Parsed once at startup (zero runtime overhead in normal launch):

```bash
/Applications/Vane.app/Contents/MacOS/Vane --open-panel --tab overview --appearance dark
/Applications/Vane.app/Contents/MacOS/Vane --dump-metrics
/Applications/Vane.app/Contents/MacOS/Vane --capture-screenshots /tmp/vane-shots
```
