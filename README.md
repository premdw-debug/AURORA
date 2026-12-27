# AURORA

A native, local-first macOS media application combining a Photo Viewer, `libmpv` Video Player, Media Library & Organizer, Vault, and Web Stream Player in a single Swift 6 + SwiftUI desktop workspace.

> **License:** **GPL-3.0-or-later** ([`LICENSE`](LICENSE); third-party inventory in [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md)).

---

## Features

1. **Photo Viewer** — instant opening, smooth zoom/pan/gestures, EXIF/color inspection, non-destructive Core Image & `CIRAWFilter` RAW adjustments, slideshow mode, and lossless-preserving export.
2. **Video Player** — `libmpv` (FFmpeg + VideoToolbox zero-copy HW decode via `CAOpenGLLayer`), embedded/external SRT and ASS/SSA subtitles, multi-track audio, speed `0.25x–16x`, A/V & subtitle sync, Quick Settings sidebar, **Open URL…** direct streaming, and a **Floating Always-On-Top Mini-Player Window**.
3. **Web Stream Player & Recording** — isolated `.nonPersistent()` `WKWebView` with multi-list ad/tracker blocking and user-initiated ScreenCaptureKit stream recording (does not overwrite existing files).
4. **Unified Local Media Library & Organizer** — folder-first browsing without forced import, GRDB + SQLite (WAL + FTS5 + `secure_delete`), `v5_removed_items` tombstones (removed items stay gone on rescan until their top-level folder is removed and re-added), `FSEvents` live watching, on-device Vision OCR/classification search, favorites, ratings, collections, smart collections, tags, exact duplicate detection, batch rename/convert, contact sheets, and customizable shortcuts (including `⌘C` copy file URLs and `⌘D` move to Recently Deleted in the grid).
5. **Vault** — separate password (PBKDF2-HMAC-SHA256 in Keychain) and biometric-only Touch ID gate for **Hidden** and **Recently Deleted**. *(Note: original media files, SQLite catalog metadata, and disk JPEG thumbnails are not encrypted.)*

## Tech Stack

| Layer | Selection |
| --- | --- |
| **Platform** | macOS (`MACOSX_DEPLOYMENT_TARGET = 15.0` source baseline) · Apple Silicon (`arm64`) |
| **Language & UI** | Swift 6 (`SWIFT_STRICT_CONCURRENCY = complete`) · SwiftUI (`@Observable`) · AppKit bridges |
| **Images** | `ImageIO` + `Core Image` (`CIRAWFilter`) + `Metal` |
| **Video** | `libmpv` (`mpv 0.42.0_1`) + `FFmpeg 9.1_1` + `VideoToolbox` (isolated behind `MediaVideoEngine`) |
| **Persistence** | `GRDB.swift 7.12.1` (MIT) + SQLite (WAL + FTS5 + `secure_delete`) |

## Build & Run from Source

### Prerequisites
- Apple Silicon Mac with full **Xcode** (Swift 6.1+)
- Homebrew `mpv` installed under `/opt/homebrew`:
  ```bash
  brew install mpv
  ```

### Commands
```bash
# 1. Smoke-test catalog SQL migrations (v1-v5) in memory
python3 05_IMPLEMENTATION/Tools/Check-Catalog.py

# 2. Run all 60 Swift package tests + clean Debug and Release builds
05_IMPLEMENTATION/Tools/Verify-on-Mac.command

# 3. Build and launch Aurora (Debug)
05_IMPLEMENTATION/Tools/Launch-Aurora.command
```

You can also open `05_IMPLEMENTATION/Aurora.xcodeproj`, select the **Aurora-Dev** scheme on **My Mac**, and press `⌘R`.

## Distribution Notes

- **Source builds** run against your local `brew install mpv` without Apple Developer signing.
- **DMG packaging** (`05_IMPLEMENTATION/Tools/Package-DMG.sh`) bundles `libmpv` and its dependencies with `dylibbundler`, verifies rpaths and entitlements, and signs/notarizes with your Developer ID certificate + `notarytool` keychain profile.
- **macOS 15 note:** Current Homebrew `mpv` bottles target macOS `27.0`/`27.2`, while the app targets `15.0`. To distribute a prebuilt DMG that runs on macOS 15, rebuild `mpv`/`FFmpeg` targeting `15.0` first.
- **GPL-3.0 notice:** Because Homebrew `FFmpeg` is built with `--enable-gpl --enable-version3 --enable-libx264 --enable-libx265`, distributed binary DMGs must comply with GPL-3.0 (include corresponding source, build scripts, and [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md)).

## Repository Layout

- [`05_IMPLEMENTATION/`](05_IMPLEMENTATION) — Xcode project (`Aurora.xcodeproj`), `App/` target, `Packages/` (8 SPM targets + 7 test suites), `Config/`, and `Tools/`
- [`.github/workflows/ci.yml`](.github/workflows/ci.yml) — GitHub Actions CI (`Check-Catalog.py` + `Verify-on-Mac.command` on `macos-15`)
- [`LICENSE`](LICENSE) & [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md) — GPL-3.0 license and full dependency license audit
