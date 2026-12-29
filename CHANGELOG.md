# Changelog

All notable public releases of **AURORA** are documented in this file.

## [0.1.2] - 2026-12-29

### Added
- **Google Drive / Cloud Folder Access (Option A):** Added `CloudStoragePathClassifier`, `CloudHydrationState`, `FolderPicker.chooseCloudFolder()`, live `ConnectivityMonitor` (`NWPathMonitor`), sidebar `+` menu (`Add Local Folder…` / `Add Google Drive…`), offline guards preventing false missing-file marks, and stub-safe indexing/duplicate-detection checks (`65/65` package tests passing).

### Changed
- Moved the play/pause HUD to the top capsule and shared `AppleTVGlassSurface` Liquid Glass styling (`36c3ad9`).
- Updated `VideoPlayerView` to dynamically flip timeline hover previews downward and keep the top HUD clear when the OSC is docked at the top or dragged near the top edge.
- Updated version to `0.1.2` (build `3`).

### Fixed
- Guarded singular `moveToRecentlyDeleted(_:)` and `hideMediaItem(_:)` in `AppContainer+Vault.swift` against cloud URLs.
- Skipped `.notDownloaded` cloud stubs during Vision Discovery analysis (`Discovery.swift`) to avoid triggering bulk downloads.

### Release Asset
- `Aurora-0.1.2-arm64.dmg` (`36,699,599` bytes, ad-hoc signed / not notarized)
- SHA-256: `4a30ee0452cf49f8ae9570055023b86bd1545ca7d5c888f5fbe6b62dcfd830b0`

## [0.1.1] - 2026-12-27

### Changed
- Compacted the video player on-screen controller (OSC) and refined Liquid Glass styling ([#1](https://github.com/premdw-debug/AURORA/pull/1)).
- Updated version to `0.1.1` (build `2`) and added `MACOSX_DEPLOYMENT_TARGET` override support in `05_IMPLEMENTATION/Tools/Package-DMG.sh` ([#2](https://github.com/premdw-debug/AURORA/pull/2)).

### Fixed
- Fixed `CIContext` Swift 6 concurrency compatibility on Xcode 16.4 (`macOS 15` SDK).
- Fixed `DockIconAppearanceSync` Swift 6 actor-isolation error on Xcode 16.4 (`AuroraApp.swift`).

### Release Asset
- `Aurora-0.1.1-arm64.dmg` (`36,677,737` bytes, ad-hoc signed / not notarized)
- SHA-256: `8fe06e36a90cc0f12346773b6e62233e843b1976017c6e7d8e269a51ad132beb`

## [0.1.0] - 2026-12-27

### Added
- Initial public open-source release under GNU GPL v3.0 (`LICENSE`).
- Unified native macOS Swift 6 + SwiftUI app: Photo Viewer (`ImageIO` / Core Image / `CIRAWFilter`), `libmpv` Video Player (`FFmpeg` + `VideoToolbox` zero-copy HW decode + Floating Mini-Player), Folder-First Media Library (`GRDB.swift` + SQLite WAL/FTS5 + `secure_delete` + `v5_removed_items` tombstones + `FSEvents` + Vision OCR/classification search), Vault (Keychain PBKDF2-HMAC-SHA256 + biometric-only Touch ID), and sandboxed Web Stream Player with ad blocking & ScreenCaptureKit recording.
- Customizable media grid shortcuts including `⌘C` (copy file URLs) and `⌘D` (move to Recently Deleted).
- Community templates (`CONTRIBUTING.md`, `SECURITY.md`, issue forms, PR template), `THIRD_PARTY_LICENSES.md`, and GitHub Actions CI.
