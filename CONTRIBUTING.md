# Contributing to AURORA

Thank you for your interest in contributing to AURORA!

## Development Setup

1. Use an **Apple Silicon (`arm64`)** Mac with full **Xcode** (Swift `6.1+`).
2. Install `mpv` via native Homebrew:
   ```bash
   brew install mpv
   ```
3. Clone the repository and open `05_IMPLEMENTATION/Aurora.xcodeproj` (scheme **`Aurora-Dev`**) or run from Terminal.

## Before Opening a Pull Request

Run both verification checks from the repository root:

```bash
python3 05_IMPLEMENTATION/Tools/Check-Catalog.py
05_IMPLEMENTATION/Tools/Verify-on-Mac.command
```

Please make sure:
- **Zero Swift 6 concurrency errors** (`SWIFT_STRICT_CONCURRENCY = complete` is enabled across the app and all local SPM targets).
- **All 60+ Swift Testing tests pass** (`swift test` inside `05_IMPLEMENTATION/Packages`), and add new unit tests for new database migrations, indexing behavior, or media engine changes.
- **No media, personal paths, credentials, or `.build/` artifacts** are included in commits.
- **Safe catalog & file behavior:** Never silently delete or overwrite user media files, and keep SQLite schema changes covered in `Check-Catalog.py` + `AuroraDatabaseTests`.
- **License compatibility:** Contributions are licensed under **GPL-3.0-or-later** ([`LICENSE`](LICENSE)). Do not add dependencies with GPL-3.0-incompatible licenses.
