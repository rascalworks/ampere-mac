# Ampere for Mac

A native macOS music player and internet radio deck inspired by classic audio hardware. Built with Swift, SwiftUI, and `AVAudioEngine` for macOS 14 Sonoma or later (Apple Silicon + Intel).

Homepage: [ampere.rascalworks.dev](https://ampere.rascalworks.dev)

## Features

- **Internet Radio** — Browse, search, favorite, and stream public stations from Radio Browser, SomaFM, and Radio Paradise, with live ICY track titles and automatic reconnection.
- **Local Audio & Playlists** — Play MP3, M4A, AAC, FLAC, WAV, and AIFF files, scan music folders, drag-and-drop tracks, and save/load playlists.
- **9-Band Equalizer** — Real-time parametric EQ with preamp and built-in presets (Flat, Bass, Treble, Loud, Vocal).
- **Butterchurn / MilkDrop Visualizers** — Hardware-accelerated WebGL2 MilkDrop presets, fullscreen mode, a native Grid Scope fallback, and support for importing your own `.milk` and Butterchurn `.json` presets.
- **Menu Bar & Desktop Widget** — Live GPU-composited menu bar spectrum, compact mini-player bar, and a 1×1 macOS desktop WidgetKit player.

## Install

### Homebrew

```bash
brew install --cask app-dist/tap/ampere
```

### Direct Download

Download the latest signed and notarized universal DMG from [GitHub Releases](https://github.com/app-dist/ampere-releases/releases), open it, and drag **Ampere.app** to Applications.

## Custom Visualizers

Open the **Visualizers** drawer and click **Add .milk / .json** (or drag and drop `.milk` / Butterchurn `.json` files straight onto the player). Imported presets are stored in `~/Library/Application Support/Ampere/Presets/` and appear at the top of the MilkDrop list.

## Build from Source

Requires macOS 14+ and Xcode (Xcode 27+ recommended).

### Xcode

```bash
open Ampere.xcworkspace
```

Run the **Ampere** scheme, which builds:

| Target | Description |
|---|---|
| `Ampere` | Main macOS application (`App/Info.plist`, `App/AppIcon.png`) |
| `AmpereWidget` | 1×1 macOS desktop widget extension embedded in the app |
| `AmpereAudio` | Audio engine, streaming pipeline, radio catalog, playlists, and preferences |
| `AmpereAudioTests` | Unit test suite |

### Swift Package Manager

```bash
swift build --product AmperePlayerApp
swift test
```

## Project Layout

```
App/                    Info.plist template, app icon, widget entitlements
Sources/AmpereAudio     AudioGraph, StreamPipeline, LocalPlayer, RadioController, playlists, presets
Sources/AmperePlayerApp Main UI, menu bar spectrum, Butterchurn host, widget publisher
Sources/AmpereWidget    1×1 WidgetKit desktop widget
Tests/AmpereAudioTests  Unit tests
Tools/                  Widget embedding build hook
release.conf            Release metadata and packaging configuration
```

App preferences, playlists, and custom presets are stored under `~/Library/Application Support/Ampere/`.

## Maintainers

See [RELEASING.md](RELEASING.md) for signing, notarization, and Homebrew release instructions.

## License

Licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE) — free to copy, modify, and share for noncommercial use; commercial use is not permitted without separate permission. Third-party visualizer licenses are included in `Sources/AmperePlayerApp/Resources/Licenses/` and viewable in **Help → Licenses**.
