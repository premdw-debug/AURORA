# Third-Party Licenses — AURORA

> **Last Audited:** December 27, 2026 (`arm64` macOS, Xcode 27.3, Homebrew `mpv 0.42.0_1`).  
> **Project License:** **GPL-3.0-or-later** (verbatim GNU GPLv3 text in [`LICENSE`](LICENSE)). When distributing prebuilt binaries, include corresponding source, build scripts, and third-party notices.

## Swift Package Dependency

| Library | Version | License | Distribution Requirement |
| --- | --- | --- | --- |
| `GRDB.swift` | `7.12.1` | MIT | Include copyright and MIT license notice (verified in `GRDB.swift/LICENSE`). |

## Transitive Homebrew Native Libraries (`libmpv.2.dylib` — 50 dylibs across 42 formulas)

If you **do not** bundle native libraries (source-only build using the user's own `brew install mpv`), AURORA does not redistribute these dylibs. If you **bundle** them in a DMG (e.g., via [`05_IMPLEMENTATION/Tools/Package-DMG.sh`](05_IMPLEMENTATION/Tools/Package-DMG.sh)), the licenses below apply.

### FFmpeg Build Configuration (Audited)

Installed Homebrew `ffmpeg 9.1_1` is built with:

```text
--enable-gpl --enable-version3 --enable-libsvtav1 --enable-libopus
--enable-libx264 --enable-libmp3lame --enable-libdav1d --enable-libvmaf
--enable-libvpx --enable-libx265 --enable-openssl --enable-videotoolbox
--enable-audiotoolbox
```

Because `--enable-gpl`, `--enable-version3`, `libx264`, and `libx265` are enabled, the current Homebrew `FFmpeg` + `mpv` bundle is **GPL-3.0-or-later**. Distributing it in a DMG triggers GPL-3.0 obligations (corresponding source / written offer, build scripts, copyright & license notices, and a GPL-3.0-compatible license for AURORA's combined work). To distribute under a permissive license (MIT/Apache-2.0) or LGPL-only terms, rebuild `FFmpeg` and `mpv` without `--enable-gpl`, `x264`, `x265`, or `rubberband`.

### 1. GPL Formulas (4)

| Formula | Version | Dylib(s) | SPDX License (`brew info`) | Requirement if Bundled |
| --- | --- | --- | --- | --- |
| `ffmpeg` | `9.1_1` | `libavcodec.63.24.100`, `libavdevice.63.5.100`, `libavfilter.12.8.100`, `libavformat.63.16.100`, `libavutil.61.19.100`, `libswresample.7.6.100`, `libswscale.10.5.100` | **GPL-3.0-or-later** | GPL-3.0 source/offer + notices + GPL-3.0-compatible combined work (or rebuild LGPL) |
| `x264` | `r3222` | `libx264.165.dylib` | **GPL-2.0-or-later** | GPL obligations (linked via `ffmpeg`) |
| `x265` | `4.4` | `libx265.224.dylib` | **GPL-2.0-or-later** | GPL obligations (linked via `ffmpeg`) |
| `rubberband` | `4.0.0` | `librubberband.3.dylib` | **GPL-2.0-or-later** | GPL obligations (linked via `mpv`) |

### 2. Dual / Mixed Licenses Including GPL (7)

| Formula | Version | Dylib | SPDX License (`brew info`) | Notes |
| --- | --- | --- | --- | --- |
| `mpv` | `0.42.0_1` | `libmpv.2.dylib` | `GPL-2.0-or-later AND LGPL-2.1-or-later` | GPL as built here because it links GPL `ffmpeg` & `rubberband` |
| `fribidi` | `1.0.18` | `libfribidi.0.dylib` | `GPL-2.0-or-later AND LGPL-2.1-or-later` | Verify library-only vs CLI tools; dynamic link + LGPL notice |
| `gettext` | `1.0` | `libintl.8.dylib` | `GPL-3.0-or-later AND LGPL-2.1-or-later` | Verify `libintl` terms (typically LGPL-2.1+); include notices |
| `graphite2` | `1.3.15` | `libgraphite2.3.3.1.dylib` | `MIT OR MPL-2.0 OR LGPL-2.1-or-later OR GPL-2.0-or-later` | Can elect MIT + notice |
| `uchardet` | `0.0.8` | `libuchardet.0.0.8.dylib` | `MPL-1.1 OR GPL-2.0-or-later OR LGPL-2.1-or-later` | Can elect MPL-1.1 or LGPL-2.1+ |
| `xz` | `5.8.5` | `liblzma.5.dylib` | `0BSD AND GPL-2.0-or-later` | `liblzma` itself is 0BSD; verify & include notices |
| `zstd` | `1.6.0` | `libzstd.1.6.0.dylib` | `(BSD-3-Clause OR GPL-2.0-only) AND BSD-2-Clause AND MIT` | Can elect BSD-3-Clause + notices |

### 3. LGPL Formulas (6 — dynamic linking + LGPL notice + relink/source offer)

| Formula | Version | Dylib | SPDX License (`brew info`) |
| --- | --- | --- | --- |
| `glib` | `2.90.1` | `libglib-2.0.0.dylib` | `LGPL-2.1-or-later` |
| `lame` | `4.1` | `libmp3lame.0.dylib` | `LGPL-2.0-or-later` |
| `libbluray` | `1.5.0` | `libbluray.4.dylib` | `LGPL-2.1-or-later` |
| `libplacebo` | `7.387.0` | `libplacebo.387.dylib` | `LGPL-2.1-or-later` |
| `libudfread` | `1.2.0` | `libudfread.3.dylib` | `LGPL-2.1-or-later` |
| `mpg123` | `1.34.1` | `libmpg123.0.dylib` | `LGPL-2.1-only` |

### 4. Permissive / Copyfree Formulas (25 — include copyright/license notices; Apache-2.0 requires `NOTICE` if present)

| Formula | Version | Dylib(s) | SPDX License (`brew info`) |
| --- | --- | --- | --- |
| `brotli` | `1.2.1` | `libbrotlicommon.1.2.1.dylib`, `libbrotlidec.1.2.1.dylib` | `MIT` |
| `dav1d` | `1.5.5` | `libdav1d.7.dylib` | `BSD-2-Clause` |
| `fontconfig` | `2.18.3` | `libfontconfig.1.dylib` | `HPND-sell-variant AND Unicode-3.0 AND MIT-Modern-Variant AND MIT AND LicenseRef-Homebrew-public-domain` |
| `freetype` | `2.15.0` | `libfreetype.6.dylib` | `FTL` |
| `harfbuzz` | `15.1.0` | `libharfbuzz.0.dylib` | `MIT` |
| `jpeg-turbo` | `3.2.2` | `libjpeg.8.3.2.dylib` | `IJG AND Zlib AND BSD-3-Clause` |
| `libarchive` | `3.8.12` | `libarchive.13.dylib` | `BSD-2-Clause` |
| `libass` | `0.17.5_1` | `libass.9.dylib` | `ISC` |
| `libb2` | `0.98.1` | `libb2.1.dylib` | `CC0-1.0` |
| `libpng` | `1.6.59` | `libpng16.16.dylib` | `libpng-2.0` |
| `libsamplerate` | `0.2.2` | `libsamplerate.0.2.2.dylib` | `BSD-2-Clause` |
| `libunibreak` | `8.0.1` | `libunibreak.8.dylib` | `Zlib` |
| `libvmaf` | `3.2.1` | `libvmaf.3.dylib` | `BSD-2-Clause-Patent` |
| `libvpx` | `1.17.0` | `libvpx.12.dylib` | `BSD-3-Clause` |
| `little-cms2` | `2.20` | `liblcms2.2.dylib` | `MIT` |
| `luajit` | `2.1.1795877850` | `libluajit-5.1.2.1.1795877850.dylib` | `MIT` |
| `lz4` | `1.11.1` | `liblz4.1.11.1.dylib` | `BSD-2-Clause` |
| `mujs` | `1.3.11` | `libmujs.dylib` | `ISC` |
| `openssl@4` | `4.1.1` | `libcrypto.4.dylib`, `libssl.4.dylib` | `Apache-2.0` |
| `opus` | `1.6.1` | `libopus.0.dylib` | `BSD-3-Clause` |
| `pcre2` | `10.49` | `libpcre2-8.0.dylib` | `BSD-3-Clause` |
| `shaderc` | `2026.5` | `libshaderc_shared.1.dylib` | `Apache-2.0` |
| `svt-av1` | `4.3.0` | `libSvtAv1Enc.4.3.0.dylib` | `BSD-3-Clause` |
| `vulkan-loader` | `1.4.370.0` | `libvulkan.1.4.370.dylib` | `Apache-2.0` |
| `zimg` | `3.0.6` | `libzimg.2.dylib` | `WTFPL` |

> **Minimum macOS Note (Audited December 27, 2026):** While `Aurora.app` targets `minos 15.0`, **49 of the 50** Homebrew dylibs above have `minos 27.0` (41) or `27.2` (8); only `librubberband.3.dylib` is `11.0`. Rebuilding `mpv` and `FFmpeg` for macOS 15.0 (or raising the deployment target) is required before distributing a prebuilt DMG for macOS 15+.
