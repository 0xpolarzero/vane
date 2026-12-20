# Vane

A lightweight, native macOS menu bar system monitor for Apple Silicon. Written in pure Swift, C, and AppKit — no Electron, no SwiftUI, no background subprocesses, and no `sudo`.

## Install & Run

```bash
make install
open /Applications/Vane.app
```

To enable Launch at Login, toggle it in **Settings** or run:

```bash
/Applications/Vane.app/Contents/MacOS/Vane --set-login-item on
```

Other targets: `make test` runs unit tests, `make benchmark` runs the local Release profiling suite, `make app` builds `build/Vane.app` without installing, and `make clean` removes build artifacts.

## What It Shows

- **Menu Bar** — Toggleable CPU %, GPU %, Memory (GB or %), temperature, fan RPM, network ↓/↑, and battery % in *Minimal*, *Compact Text*, or *Micro-Bars* style. Left-click to toggle the dashboard; right-click for quick actions.
- **Overview** — Live CPU (with P-core / E-core cluster meters), GPU, Memory breakdown, remaining Storage & disk I/O, Network throughput & Wi-Fi/VPN status, Fans & Thermals, and Battery & Power (including macOS 80% Hold).
- **Processes** — Searchable process list sorted by CPU %, Memory, or CPU Time, with safe Quit and Force Quit for your own processes.
- **Sensors** — All detected cooling fans (current, target, min/max RPM) and grouped hardware temperature sensors.
- **Settings** — Menu bar modules and display style, idle/active refresh cadences, an opt-in runaway-CPU notification, and Launch at Login.

Pin the popover with the top-right pin button to detach it into an always-on-top floating window. Full Dark and Light Mode support included.

| Shortcut | Action |
|---|---|
| `⌘1` – `⌘4` | Switch tabs (Overview, Processes, Sensors, Settings) |
| `⌘,` | Open Settings |
| `Esc` | Close unpinned popover |
| `⌘Q` | Quit Vane |

## Footprint

Measured on the Release `/Applications/Vane.app` build on an Apple M4 Max (macOS 27.2.1):

| Metric | Measured |
|---|---:|
| Binary size (`arm64`) | 1.1 MB |
| Idle CPU (menu bar only) | 0.02% (0.11 mW) |
| Idle memory | 14.1 MB |
| Idle wakeups | 0.00/s pkg idle (0.35/s intr) |
| Active dashboard (1 Hz) | < 1% CPU (4.7 mW), 28 MB memory |
| Memory leaks / Disk writes / Subprocesses | 0 / 0 B / 0 |

## Why It's Lightweight

- **Adaptive sampling** — Suspends completely when the display sleeps. When the dashboard is closed, a single coalesced 3-second timer reads only the metrics enabled in your menu bar.
- **Direct system calls** — Reads telemetry in-process from macOS kernel and hardware APIs instead of spawning CLI tools.
- **Pure AppKit** — Renders charts and menu bar updates directly with CoreGraphics and CoreText, with no SwiftUI, WebView, or idle animations.
- **Reclaims memory on close** — Tears down dashboard views and temporary buffers as soon as the unpinned popover closes.

## Requirements

- macOS 14 or later on Apple Silicon
- Xcode / Swift 6 to build from source
