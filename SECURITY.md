# Security Policy

## Reporting a Vulnerability

If you discover a security or privacy vulnerability in AURORA, please **do not** open a public issue with exploit details.

Instead, report it privately via **GitHub Security Advisories** (`Security` → `Advisories` → `Report a vulnerability`) or contact the maintainer through GitHub (`@premdw-debug`). Include:
- Affected version / commit SHA and macOS version
- Steps to reproduce or minimal proof of concept
- Potential impact (e.g., App Sandbox escape, SQLite/FTS5 leak, WebKit navigation bypass, Vault bypass)

## Scope & Known Security Model

To keep expectations transparent:
- **App Sandbox & WebKit isolation:** AURORA runs sandboxed (`com.apple.security.app-sandbox = true`). Web streams load inside an ephemeral `.nonPersistent()` `WKWebView` that blocks popups, downloads, open panels, and cross-site top-level navigation.
- **Vault boundary:** Hidden and Recently Deleted are gated in the UI by an independent PBKDF2-HMAC-SHA256 Keychain password and biometric-only Touch ID (`LAContext` without macOS login password fallback). **Original media files on disk, `catalog.sqlite` metadata/backups, and cached disk thumbnails are not encrypted.**
- **Local testing data:** Never commit real personal media, Keychain secrets, Developer ID certificates, or `notarytool` credentials.
