<div align="center">
  <img src="05_IMPLEMENTATION/App/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="AURORA app icon" width="112" height="112">
  <h1>AURORA</h1>
  <p><strong>A fast, folder-first native macOS media app — Photo Viewer, <code>libmpv</code> Video Player, and local Library in one Swift 6 + SwiftUI workspace.</strong></p>
  <p>
    <a href="https://github.com/premdw-debug/AURORA/releases/latest"><img src="https://img.shields.io/github/v/release/premdw-debug/AURORA?label=Release&color=0A84FF" alt="Latest Release"></a>
    <a href="https://github.com/premdw-debug/AURORA/actions/workflows/ci.yml"><img src="https://github.com/premdw-debug/AURORA/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
    <img src="https://img.shields.io/badge/macOS-15.0%2B_source-000000?logo=apple" alt="macOS 15.0+ source">
    <img src="https://img.shields.io/badge/Apple_Silicon-arm64-555555" alt="Apple Silicon arm64">
    <img src="https://img.shields.io/badge/Swift-6.1%2B-F05138?logo=swift&logoColor=white" alt="Swift 6.1+">
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue" alt="License: GPL-3.0"></a>
  </p>
</div>

**Why AURORA?** Browse your existing folders directly without forced library imports, view photos & RAW files alongside `libmpv` hardware-decoded videos in a single window, and search everything locally with FTS5 + on-device Vision OCR — **zero accounts, zero subscriptions, zero telemetry**.

---

## Download

Get the latest prebuilt Apple Silicon DMG from [**Releases → AURORA 0.1.2**](https://github.com/premdw-debug/AURORA/releases/tag/v0.1.2):

- **Asset:** `Aurora-0.1.2-arm64.dmg` (`36,699,599` bytes)
- **SHA-256:** `4a30ee0452cf49f8ae9570055023b86bd1545ca7d5c888f5fbe6b62dcfd830b0`
- **Requirements:** Apple Silicon Mac (`arm64`) · **macOS 27.0 or later** *(some bundled Homebrew media libraries are built for macOS 27.2, so certain formats may not work correctly on 27.0 or 27.1)*
- **First launch (not notarized):** This build is ad-hoc signed, so macOS Gatekeeper will block it the first time. Move `Aurora.app` to `/Applications`, try to open it, then go to **System Settings → Privacy & Security** and click **"Open Anyway"**.

*(To run on **macOS 15.0+**, build from source below against your local Homebrew `mpv`.)*

---

## Key Capabilities

| Area | Highlights |
| --- | --- |
| **Photo Viewer** | Instant decoding (`ImageIO`), smooth zoom/pan/gestures, EXIF & color inspection, multi-frame TIFF/GIF/WebP stepping, slideshow mode, and non-destructive Core Image + `CIRAWFilter` RAW adjustments with lossless-preserving export (`JPEG`/`PNG`/`HEIC`/`TIFF`). |
| **Video Player** | Broad codec/container playback via `libmpv` (`FFmpeg` + zero-copy `VideoToolbox` hardware decode on `CAOpenGLLayer`), compact Liquid Glass on-screen controller (Floating / Top / Bottom modes, dragging, hover previews), embedded/external SRT & ASS/SSA subtitles, multi-track audio, speed `0.25x–16x`, A/V & subtitle sync, Quick Settings sidebar, **Open URL…** streaming, and a **Floating Always-On-Top Mini-Player Window**. |
| **Web Stream & Recording** | Sandboxed `.nonPersistent()` `WKWebView` with multi-list ad/tracker blocking and user-initiated **ScreenCaptureKit** stream recording (never overwrites existing files). |
| **Folder-First Library** | Browse local and **Google Drive / CloudStorage** folders directly without copying originals (offline-safe & stub-safe indexing); **GRDB + SQLite** (WAL, FTS5, `PRAGMA secure_delete`), `v5_removed_items` tombstones (removed items stay gone on rescan until their top-level folder is removed & re-added), `FSEvents` live watching, on-device Vision OCR & image classification search, favorites, 5-star ratings, collections, smart collections, tags, exact SHA-256 duplicate finder, batch rename/convert, and PDF/PNG contact sheets. |
| **Vault** | Independent Keychain PBKDF2-HMAC-SHA256 password and biometric-only Touch ID gate for **Hidden** and **Recently Deleted** *(does not fall back to the macOS login password)*. |
| **Keyboard-First UX** | Command Palette (`⌘K`) and customizable shortcuts in **Settings → Shortcuts** (`⌘,`), including `⌘C` to copy selected file URLs and `⌘D` to move items to Recently Deleted. |

---

## Architecture & Tech Stack

| Layer | Selection |
| --- | --- |
| **Platform** | macOS (`MACOSX_DEPLOYMENT_TARGET = 15.0` source baseline) · Apple Silicon (`arm64`) |
| **Language & UI** | Swift 6 (`SWIFT_STRICT_CONCURRENCY = complete`) · SwiftUI (`@Observable`) · AppKit bridges |
| **Imaging** | `ImageIO` · `Core Image` (`CIRAWFilter`) · `Metal` · `Vision` |
| **Video** | `libmpv` (`CLibMPV` + `MediaVideoEngine`) · `FFmpeg` · `VideoToolbox` |
| **Storage** | `GRDB.swift 7.12.1` (MIT) · SQLite (WAL + FTS5 + `secure_delete`) |
| **Packages** | `AuroraCore`, `AuroraDesignSystem`, `FileAccessService`, `AuroraDatabase`, `MediaImageEngine`, `MediaVideoEngine`, `AuroraIndexing`, `CLibMPV` |

---

## Build & Run from Source

### Prerequisites
- Apple Silicon Mac (`arm64`)
- **macOS 15.0+** and full **Xcode** (with Swift `6.1+`; **Xcode 26+** enables macOS 26 Liquid Glass styling)
- Native Apple Silicon Homebrew `mpv` under `/opt/homebrew`:
  ```bash
  brew install mpv
  ```

### CLI Verification & Launch
```bash
# 1. Smoke-test catalog SQL migrations (v1-v5), triggers, and FTS5 integrity in memory
python3 05_IMPLEMENTATION/Tools/Check-Catalog.py

# 2. Run all 65 Swift package tests + clean Debug and Release Xcode builds
05_IMPLEMENTATION/Tools/Verify-on-Mac.command

# 3. Build and launch AURORA (Aurora-Dev)
05_IMPLEMENTATION/Tools/Launch-Aurora.command
```

Or open [`05_IMPLEMENTATION/Aurora.xcodeproj`](05_IMPLEMENTATION/Aurora.xcodeproj), select the **`Aurora-Dev`** scheme and **My Mac**, and press **`⌘R`**.

---

## Privacy & Security Transparency

- **Local-first by design:** No accounts, no analytics, no telemetry, and no ad SDKs. Outbound networking (`com.apple.security.network.client`) is used only for user-initiated **Open URL…** and **WebConnect…** stream playback inside an ephemeral `.nonPersistent()` WebKit data store.
- **Vault boundaries:** The Vault gates access to **Hidden** and **Recently Deleted** inside the app UI. Original media files on disk, SQLite catalog metadata (`catalog.sqlite` and migration backups), and cached JPEG thumbnails are **not encrypted** — do not treat AURORA's Vault as disk encryption against someone with filesystem access to your Mac user account.
- **Reporting vulnerabilities:** See [`SECURITY.md`](SECURITY.md).

---

## Distribution & License Notes

- **License:** AURORA is licensed under the **GNU General Public License v3.0 or later** ([`LICENSE`](LICENSE)).
- **Third-party licenses:** See [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md) for the full audited inventory (`GRDB.swift 7.12.1` and all 42 transitive Homebrew formulas).
- **Prebuilt DMG packaging:** [`05_IMPLEMENTATION/Tools/Package-DMG.sh`](05_IMPLEMENTATION/Tools/Package-DMG.sh) bundles `libmpv` and its 50 dylibs via `dylibbundler`, strips `/opt/homebrew` and duplicate/escaping `LC_RPATH` entries, verifies `minos` & entitlements (`get-task-allow` absent), supports overriding `MACOSX_DEPLOYMENT_TARGET`, and signs/notarizes with your Developer ID certificate + `notarytool` keychain profile.
  - **GPL-3.0 compliance:** Any distributed binary DMG linking Homebrew's `--enable-gpl --enable-version3` `FFmpeg` must include corresponding source, build scripts, and [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md).

---

## Repository Layout

```text
.
├── .github/                  # CI workflow, issue forms, and PR template
├── 05_IMPLEMENTATION/
│   ├── App/                  # SwiftUI & AppKit app target + Resources (entitlements, localization, assets)
│   ├── Aurora.xcodeproj/     # Xcode project & shared schemes (Aurora-Dev, Aurora-Release)
│   ├── Config/               # Base, Debug, and Release .xcconfig files
│   ├── Packages/             # Local Swift packages (8 library/system targets, 7 Swift Testing suites)
│   └── Tools/                # Check-Catalog.py, Verify-on-Mac.command, Launch-Aurora.command, Package-DMG.sh
├── CHANGELOG.md
├── CONTRIBUTING.md
├── LICENSE                   # GNU GPL v3.0
├── README.md
├── SECURITY.md
└── THIRD_PARTY_LICENSES.md
```
