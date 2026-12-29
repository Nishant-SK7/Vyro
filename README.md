<div align="center">

<img src="Resources/AppIcon/vyro-icon.svg" alt="Vyro Logo" width="112" />

# Vyro

**A native macOS video player powered by `libmpv` — with Liquid Glass UI, real-time Metal Ambient Mode, offline-first metadata, and zero Homebrew required.**

[![Download for macOS (Apple Silicon)](https://img.shields.io/badge/Download-macOS%20Apple%20Silicon%20(.dmg)-FF8A3D?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/Nishant-SK7/Vyro/releases/latest/download/Vyro-arm64.dmg)
[![Latest Release](https://img.shields.io/github/v/release/Nishant-SK7/Vyro?style=for-the-badge&color=2b2d42&label=Release)](https://github.com/Nishant-SK7/Vyro/releases/latest)
[![Total Downloads](https://img.shields.io/github/downloads/Nishant-SK7/Vyro/total?style=for-the-badge&color=2b2d42&label=Downloads)](https://github.com/Nishant-SK7/Vyro/releases)

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-111111?style=flat-square&logo=apple&logoColor=white)](https://github.com/Nishant-SK7/Vyro/releases/latest)
[![Apple Silicon](https://img.shields.io/badge/Arch-arm64-111111?style=flat-square)](https://github.com/Nishant-SK7/Vyro/releases/latest)
[![Swift](https://img.shields.io/badge/Swift-5.10%2B-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![GitHub Stars](https://img.shields.io/github/stars/Nishant-SK7/Vyro?style=flat-square&color=FF8A3D)](https://github.com/Nishant-SK7/Vyro/stargazers)
[![Issues](https://img.shields.io/github/issues/Nishant-SK7/Vyro?style=flat-square&color=2b2d42)](https://github.com/Nishant-SK7/Vyro/issues)

[Download](#-download--install) • [Screenshots](#-screenshots) • [Features](#-features) • [Shortcuts](#-keyboard-shortcuts) • [Build from Source](#-build-from-source) • [Report a Bug](https://github.com/Nishant-SK7/Vyro/issues/new) • [Request a Feature](https://github.com/Nishant-SK7/Vyro/issues/new)

</div>

---

## 📸 Screenshots

<p align="center">
  <img src="docs/screenshots/home.png" alt="Vyro Home Screen" width="100%" />
</p>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/series-detail.png" alt="Series Detail View with Cast & Episodes" width="100%" /><br/>
      <sub><b>Series Detail</b> — Metadata, episodes &amp; cast portraits</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/library.png" alt="Vyro Library View" width="100%" /><br/>
      <sub><b>Library</b> — Auto-grouped movies &amp; shows</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/player-osc.png" alt="Player with Liquid Glass Controls" width="100%" /><br/>
      <sub><b>Player</b> — Liquid Glass floating controls</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/player-inspector.png" alt="Player Inspector and 10-Band Equalizer" width="100%" /><br/>
      <sub><b>Inspector</b> — Audio tracks, 10-band EQ &amp; Ambient presets</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/screenshots/ambient-mode.png" alt="Real-time Metal Ambient Mode" width="100%" /><br/>
  <sub><b>Metal Ambient Mode</b> — Edge-sampled sRGB glow with automatic black-bar detection</sub>
</p>

---

## ✨ Features

- **Native `libmpv` Playback** — Plays virtually any video/audio format (MKV, MP4, WebM, MOV, AVI, HLS, RTSP, RTMP, SMB, WebDAV) with hardware-accelerated decoding, Anime4K GLSL shaders, A-B looping, snapshots, and playback recording.
- **Liquid Glass Floating Controls** — Translucent, draggable pill OSC and Settings popover (`⌘S`), anchored above the gear icon, with auto-hide even while paused and a series-only episode queue popover.
- **Real-Time Metal Ambient Mode** — Samples frame edges in `sRGB` with automatic baked-in cinema-bar detection and instant scene-cut response across 5 presets (`Off`, `Subtle`, `Balanced`, `Vivid`, `Max`).
- **Infuse-Style Offline-First Library** — Scans only folders you explicitly grant read-only access to; silently fetches high-res movie posters, ratings, synopses, episode grouping, and cast portraits in the background, then caches everything locally in SQLite so no internet is needed afterward.
- **Smart Restart / Continue Prompt** — Resumable videos start playing from `0:00` in the background with a compact glass card offering **Continue** or **Restart** with a live 5-second reverse countdown (auto-restarts at `0:00` if untouched).
- **VLC-Style Shortcuts + Hold Space `2×`** — Full macOS VLC shortcut suite, plus tap `Space` for Play/Pause and hold `Space` for temporary `2×` playback speed.
- **Timeline Hover Preview** — Instant VideoToolbox-accelerated storyboard scrubbing thumbnails cached per file.
- **Self-Contained `.dmg`** — Bundles `libmpv`, `ffmpeg`, `ffprobe`, and 50 transitive runtime libraries inside `Vyro.app`. No Homebrew required.

---

## 📥 Download & Install

> **Requirements:** Mac with **Apple Silicon** (`M1` / `M2` / `M3` / `M4` or newer) running **macOS 14.0 (Sonoma)** or later.

1. Click the **Download** button above (or visit the [**Releases page**](https://github.com/Nishant-SK7/Vyro/releases/latest)) and grab **`Vyro-arm64.dmg`**.
2. Open **`Vyro-arm64.dmg`** and drag **Vyro.app** into your **Applications** folder.
3. Launch **Vyro** from Applications or Spotlight.

<details>
<summary><b>⚠️ First launch says "Vyro can't be opened" / damaged / unverified developer?</b></summary>

<br>

Vyro is currently **ad-hoc signed** (not yet notarized with an Apple Developer ID), so macOS Gatekeeper flags the first launch on downloaded builds.

- **Option 1 (UI):** Right-click (Control-click) **Vyro.app** in Applications → **Open** → click **Open** in the dialog. (Or go to **System Settings → Privacy & Security** → **Open Anyway**.)
- **Option 2 (Terminal):**
  ```zsh
  xattr -cr /Applications/Vyro.app
  ```

</details>

---

## ⌨️ Keyboard Shortcuts

<details>
<summary><b>Click to expand all shortcuts</b></summary>

<br>

### Playback & Navigation
| Shortcut | Action |
| :--- | :--- |
| `Space` | Play / Pause (tap) |
| `Hold Space` | Temporary `2×` speed boost (release to restore) |
| `⌘F` / `⌃⌘F` / `F` | Toggle fullscreen |
| `Esc` | Close popover → exit fullscreen → return Home |
| `Double-click bar` | Toggle window Fill (Home & Player) |
| `←` / `→` | Short jump (-10s / +10s) |
| `⇧←` / `⇧→` | Fine exact jump (-1s / +1s) |
| `⌃⌘←` / `⌃⌘→` | Very short jump (-3s / +3s) |
| `⌥←` / `⌥→` | Seek -30s / +30s |
| `⌘⇧←` / `⌘⇧→` | Medium jump (-1m / +1m) |
| `⌘⌥⇧←` / `⌘⌥⇧→` | Long jump (-5m / +5m) |
| `E` / `.` | Next frame (step forward) |
| `,` | Previous frame (step backward) |
| `I` | Show elapsed time / position OSD |
| `+` / `-` / `=` | Speed +0.1× / -0.1× / Reset 1.0× |
| `[` / `]` | Speed -0.1× / +0.1× |

### Audio & Subtitles
| Shortcut | Action |
| :--- | :--- |
| `↑` / `↓` | Volume +5% / -5% |
| `M` | Mute / Unmute |
| `L` | Cycle audio track |
| `S` | Cycle subtitle track |
| `⇧S` | Toggle subtitles on / off |
| `J` / `H` | Subtitle delay +50ms / -50ms |

### Video Adjustments
| Shortcut | Action |
| :--- | :--- |
| `A` | Cycle aspect ratio |
| `C` | Cycle cropping ratio |
| `D` | Toggle deinterlacing |
| `Z` | Cycle zoom mode (100%–200%) |
| `⌘⌥S` | Save snapshot to Desktop |
| `⌘⇧R` | Start / stop recording playback |

### Queue, Chapters & Files
| Shortcut | Action |
| :--- | :--- |
| `⌘→` / `⌘←` | Next / previous track in queue |
| `⌃N` / `⌃P` | Next / previous title in queue |
| `⌃D` / `⌃U` | Next / previous chapter |
| `⌘Z` | Toggle shuffle / random |
| `⇧L` | Cycle repeat mode (Off → All → One) |
| `⌘S` | Toggle player Settings popover |
| `⌘O` | Open single file (temporary access) |
| `⇧⌘O` | Add allowed folder (read-only) |
| `⌘U` | Open stream URL |
| `⌘B` | Save bookmark at current timestamp |

</details>

---

## 🛠 Build from Source

<details>
<summary><b>Click to expand build instructions</b></summary>

<br>

### Prerequisites
- macOS 14.0+ on Apple Silicon (`arm64`)
- Xcode Command Line Tools (`xcode-select --install`)
- [Homebrew](https://brew.sh) packages:
  ```zsh
  brew install mpv ffmpeg
  ```

### Build & Package Standalone `.dmg`
```zsh
git clone https://github.com/Nishant-SK7/Vyro.git
cd Vyro
./Scripts/build-dmg.sh
```
Output: `build/Vyro-arm64.dmg` (self-contained with bundled `libmpv`, `ffmpeg`, `ffprobe`, and all transitive `.dylib`s).

For fast local dev builds without bundling `.dylib`s:
```zsh
BUNDLE_DEPS=0 ./Scripts/build-app.sh debug
```

### Run Self-Tests
```zsh
swift run VyroSelfTest
```

</details>

---

## 🤝 Contributing & Feedback

- Found a bug? [**Open an Issue**](https://github.com/Nishant-SK7/Vyro/issues/new)
- Have an idea? [**Request a Feature**](https://github.com/Nishant-SK7/Vyro/issues/new)
- Want to check all versions? [**Browse Releases**](https://github.com/Nishant-SK7/Vyro/releases)

<div align="center">
<sub>Built with SwiftUI, AppKit, Metal, and libmpv for Apple Silicon Macs.</sub>
</div>
