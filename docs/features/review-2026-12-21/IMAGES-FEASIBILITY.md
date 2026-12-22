# Images: is a built-in converter and resizer feasible? (#102 spike)

Spike on branch `spike/102-images`, 2026-12-21. Nothing here merges. The
probe, fixtures and temporary CI jobs are on the branch
(`spike/102-images/`, `.github/workflows/desktop.yml`).

## The answer

**Yes for thumbnails, orientation and metadata, but not for HEIC.** `vix`
0.46.0 downloads a precompiled NIF and a precompiled libvips 8.18.8 for every
target techat ships: Docker amd64 and arm64, desktop macOS arm64, Windows x64
and Linux x64, and a source install. It needs no compiler and no system
library, it loads from a release copied to another folder with a clean
environment, and it thumbnails a 12 MP JPEG in about 0.1 s and a 48 MP JPEG in
about 0.35 s using about 25 MB of libvips memory. It adds about 22 MB to every
artefact and about 0.15 s to a cold start. That bundled libvips **cannot
decode HEIC** on any target. It reads the header (size) but not the pixels:
`Support for this compression format has not been built in: HEVC (a suitable
decoder plugin is libde265)`. So HEIC conversion needs a different libvips, and
only the Docker image can have one cheaply. Build #102 as thumbnails, pixel
orientation and metadata stripping with `vix` alone (not `image`), inside
strict limits. Keep refusing HEIC on upload, and make the browser upload a
JPEG where it can. Drop "HEIC converted on upload" from #102, or make it
Docker-only.

## Per target

"Loads" means `bin/techat eval` of `spike/102-images/probe.exs` from a copy of
the release in another folder. On Unix that ran under `env -i` with only
`HOME`, `PATH=/usr/bin:/bin`, `TECHAT_DATA` and `RELEASE_TMP` set. On Windows
`PATH` was `C:\Windows\system32;C:\Windows`. "Size added" is the release size
with `vix`, `image` and `color` minus the size without them.

| Target | How vix gets libvips | Loads | Thumbnails (12 MP / 48 MP JPEG) | Reads HEIC | Size added |
|---|---|---|---|---|---|
| Docker linux/amd64 (Debian trixie, glibc) | precompiled `x86_64-linux-gnu` | yes | yes, 104 ms / 346 ms | header only; pixels fail | image 139.8 MB → 162.7 MB (+22.9 MB) |
| Docker linux/arm64 (glibc) | precompiled `aarch64-linux-gnu` | yes (native arm64 runner) | yes, 113 ms / 347 ms | header only; pixels fail | image 157.3 MB → 179.8 MB (+22.6 MB) |
| Desktop macOS arm64 | precompiled `aarch64-apple-darwin` | yes (this Mac and `macos-latest`) | yes, 102 ms / 364 ms (CI) | header only; pixels fail | release 54.4 → 76.5 MB (+22.1 MB); tarball 20.9 → 30.5 MB (+9.6 MB) |
| Desktop Windows x64 | precompiled `x86_64-windows-msvc` | yes (`windows-latest`) | yes, 119 ms / 399 ms | header only; pixels fail | +22.2 MB (vix 20.1, image 1.5, color 0.7) |
| Desktop Linux x64 | precompiled `x86_64-linux-gnu` | yes (`ubuntu-24.04`) | yes, 104 ms / 348 ms | header only; pixels fail | +21.6 MB (vix 18.9 MB `.so`, image 1.6, color 0.9) |
| Source install (`mix phx.server`) | the same precompiled download into `_build` | yes (this Mac, `mix deps.compile`) | yes | header only; pixels fail | about 18 MB in `_build`; `~/Library/Caches/elixir_make` holds the download |

The Dockerfile's builder and runner are both `debian:trixie-*-slim`, so glibc
on both architectures. The release workflow builds arm64 **under QEMU** on an
amd64 runner. I built arm64 natively on `ubuntu-24.04-arm`. The download is
picked by `:erlang.system_info(:system_architecture)`, so the same artefact
should arrive under QEMU, but I did not run that path.

### How the library arrives (read in `deps/vix/mix.exs`)

`vix` uses `elixir_make` with `cc_precompiler`. Its default mode for a
dependency is `PRECOMPILED_NIF_AND_LIBVIPS`: it downloads
`vix-nif-2.17-<target>-0.46.0.tar.gz` from the vix GitHub release. The tarball
holds `vix.so`/`vix.dll` and one shared library, `libvips-cpp.8.18.8.dylib`,
`libvips-cpp.so.8.18.8` or `libvips-42.dll`. That library is the sharp-libvips
build: `VIPS_PREFIX = /Users/runner/work/sharp-libvips/...` shows in its log
output. It bundles glib, libheif, aom, mozjpeg, libpng, libwebp, librsvg,
cairo, pango and the rest (`priv/precompiled_libvips/versions.json`). Targets
offered: `x86_64`/`aarch64`/`armv7l` Linux gnu, `x86_64`/`aarch64` Linux musl,
`x86_64`/`aarch64` Darwin and `x86_64-windows-msvc`. `allow_missing_compiler:
true`, so no C compiler is needed. The two other modes are
`PRECOMPILED_LIBVIPS` (compile only the NIF) and `PLATFORM_PROVIDED_LIBVIPS`
(compile against the system's libvips, which needs `libvips-dev` and a C
compiler).

```
$ MIX_ENV=prod mise exec -- mix deps.compile vix color image
==> vix
Downloading precompiled NIF to /Users/.../Library/Caches/elixir_make/vix-nif-2.17-aarch64-apple-darwin-0.46.0.tar.gz
```

Each library links only to system libraries (`ldd` in the amd64 image):

```
libvips-cpp.so.8.18.8 => /app/lib/vix-0.46.0/priv/precompiled_libvips/lib/libvips-cpp.so.8.18.8
libc.so.6, libresolv.so.2, libdl.so.2, libstdc++.so.6, libpthread.so.0, libm.so.6, libgcc_s.so.1
```

On macOS, `otool -L vix.so` shows `@rpath/libvips-cpp.8.18.8.dylib` plus
`libSystem` and the macOS frameworks. The runtime image already installs
`libstdc++6`, so the Dockerfile needs no change.

## HEIC

Every target fails the same way on a real HEIC: HEVC in HEIF, made on this Mac
with `sips -s format heic` (`ftyp heic`, brands `mif1 miaf MiHB heic`). This
is the macOS arm64 output, and Linux, Windows and both Docker images print the
same:

```
PROBE HEIC header: {{:ok, "heifload"}, 1512, 2016}
PROBE decode HEIC pixels: {:error, "operation build: heif: Error while loading plugin:
  Support for this compression format has not been built in: HEVC
  (a suitable decoder plugin is libde265) (11.6003)\nheifload: load error"}
```

AVIF (AV1 in HEIF) works everywhere: the probe writes one and thumbnails it.
Because the header reads, `heifload` gives width and height for a HEIC but no
pixels.

The honest options:

1. **Debian's libvips with the libde265 plugin, Docker only.** Measured in a
   `debian:trixie-20261123-slim` container on CI: `apt-get install
   libvips42t64 libheif-plugin-libde265` installs **133 packages, +157 MB**.
   Its `vips heifload photo.heic out.jpg` gives `1512x2016 uchar, 3 bands`,
   and `vips thumbnail` gives `384x512`, so it decodes. The cost: the image
   roughly doubles (140 MB to about 300 MB). The builder stage needs
   `libvips-dev` (203 packages) and `VIX_COMPILATION_MODE=PLATFORM_PROVIDED_LIBVIPS`.
   libvips drops to Debian's 8.16.1 from vix's 8.18.8. Docker and desktop
   would then behave differently. HEVC patents are the reason sharp-libvips
   leaves libde265 out, and Debian ships it anyway. I did not compile vix
   against it.
2. **Desktop and Windows with libde265.** We would have to build and ship our
   own libvips for three operating systems, which is what sharp-libvips exists
   to avoid. Not practical here.
3. **Let the device convert.** iOS Safari transcodes a picked HEIC photo to
   JPEG when the `accept` list is restricted and leaves out HEIC. It goes to
   the first type listed, so `image/jpeg` should come first. When `accept`
   includes `image/heic` or is missing, recent Safari can hand over the
   original HEIC. WebKit bugs and Apple forum threads report both behaviours
   (sources below). I found no Apple or WebKit document that settles it, and
   I had no iPhone to test. techat's message input uses `allow_upload(...,
   accept: :any)` (`lib/techat_web/message_files.ex:25`). LiveView renders no
   `accept` attribute for `:any`
   (`deps/phoenix_live_view/lib/phoenix_component.ex:3375`), so today an
   iPhone may send HEIC, and techat refuses it (`Techat.Uploads.describe_all/1`,
   `heic_name_or_type?/2`). The profile and agent photo inputs say
   `accept="image/png,image/jpeg,image/webp"`, which should already make iOS
   send PNG. The cost is small: an image-only input, or a "Photo" button,
   with `accept="image/jpeg,image/png,image/gif,image/webp"` next to the
   any-file input. It needs a check on a real iPhone. The WebKit thread
   reports that a transcode on iOS drops EXIF, which helps privacy.
4. **Convert in the browser.** A WASM HEVC decoder (libheif-js, about 1 to 2
   MB of JavaScript) would carry the same patent question in a different
   place, and techat ships no such dependency today. Not recommended.

Recommendation: option 3 now. Add option 1 only if Docker users ask for HEIC
from desktop browsers, such as AirDropped files on a Mac.

## Numbers

Environment: this Mac (Apple silicon) ran at **load average 135 to 185** from
other sessions throughout, so its wall-clock numbers are noisy. The CI runners
are quiet, so prefer their numbers.

**Size.** See the table. The libvips shared library is 18.4 MB (macOS), 18.9 MB
(Linux) and about 20 MB with the DLL (Windows). `image` adds 1.5 to 1.6 MB and
`color` 0.7 to 0.9 MB. The **macOS app bundle was not built**: `tauri build`
on a machine at load 150 was not worth it, and signing is off-limits.
`release-desktop.yml` copies `_build/prod/rel/techat/.` into
`desktop/src-tauri/resources/release` unchanged, so the bundle grows by the
release delta, +22.1 MB uncompressed and about +9.6 MB compressed (from the
tarball). The signing step finds every Mach-O `*.dylib`/`*.so`, so it would
sign `libvips-cpp.8.18.8.dylib` too (`release-desktop.yml` line 151). That is
untested.

**Cold start** (Docker, CI, from `docker start` until `bin/healthcheck` answers
200; runs 2 to 6 on a migrated data folder):

| | before | after | added |
|---|---|---|---|
| amd64 | 1124 to 1140 ms | 1266 to 1300 ms | about +160 ms |
| arm64 | 1386 to 1403 ms | 1515 to 1554 ms | about +135 ms |

Run 1 (with migrations): amd64 1478 → 1701 ms, arm64 1700 → 1944 ms. On this
Mac, interleaved starts of the two releases ranged from 10 s to 27 s because of
the load, and a difference cannot be read from them. Splitting the added work
on this Mac shows where the time goes. Loading `Vix.Nif`, which is the dlopen
plus `vips_init`, took 112 to 193 ms. Loading the modules took about 1.1 s
for vix (82 modules), 1.2 to 1.5 s for color (104) and 1.3 to 1.5 s for image
(89). On a quiet machine all of it is far less, but **two thirds of the added
code is `image` and `color`**, which techat would not need.

**Thumbnail time and memory** (`Vix.Vips.Operation.thumbnail(path, 512,
height: 512, size: :VIPS_SIZE_DOWN)`, then `.jpg[Q=80,keep=none]`). Test
photos are synthetic (gradient plus noise, Q90, EXIF orientation 6). The 12 MP
photo is 4000×3000 and 8.0 MB, and the 48 MP one is 8000×6000 and 32 MB. I
used no personal photos.

| | 12 MP JPEG | 48 MP JPEG |
|---|---|---|
| time, CI (Linux, macOS, Windows, Docker) | 102 to 119 ms | 346 to 430 ms |
| libvips peak, each alone in its own VM (this Mac) | 24.8 MB | 24.9 MB |
| process max RSS, this Mac (a bare `eval` is 95 MB) | 133 MB (+38 MB) | 155 MB (+60 MB) |
| result | 384×512, orientation applied | 384×512, orientation applied |

JPEG shrink-on-load keeps memory flat regardless of size. A PNG gets no
shrink-on-load: see the bomb below.

## Licences

`vix` is MIT. `image` is Apache-2.0 and OFL-1.1 (sample files in `priv/`).
`color` is Apache-2.0. The precompiled libvips bundle is listed in its own
`THIRD-PARTY-NOTICES.md`. libvips, glib, libheif, libexif, librsvg, pango,
fribidi and proxy-libintl are LGPLv3. cairo is MPL 1.1. aom is BSD-2 with the
AOM patent licence. The rest are MIT, BSD or zlib-style.

The prebuilt binaries are **dynamic**. The NIF links to one separate shared
library, `libvips-cpp.*`, with the LGPL parts statically linked inside it. An
MIT-licensed app may ship an LGPL library linked dynamically as long as it
ships the licence texts and notices, says where to get the corresponding
source, and leaves the library replaceable. Here the library is a separate
file, so that is met by keeping `THIRD-PARTY-NOTICES.md` (it is in
`priv/precompiled_libvips/` already) and linking the sharp-libvips and vix
sources from techat's notices. Replacing a file inside a signed macOS app
breaks its signature. I read LGPLv3's installation-information clause as
applying to consumer devices, not to a desktop app, but that reading is mine
and not legal advice.

## Safety

libvips runs **inside the BEAM** as a NIF on dirty schedulers. A crash in a
decoder (a segfault or abort) kills the whole VM: every room, every LiveView,
the API. A decoder memory bug is in the server's address space. libvips is
widely fuzzed (OSS-Fuzz), but the formats behind it (PNG, JPEG, WebP, GIF,
TIFF, HEIF, SVG through librsvg) carry a long CVE history.

What the probes showed:

| Input | Default result | Notes |
|---|---|---|
| Truncated JPEG (first half of the 12 MP file) | thumbnail **succeeds**, 384×512, bottom half grey | `fail_on: :VIPS_FAIL_ON_TRUNCATED`, `:ERROR` and `:WARNING` (on `thumbnail`, `jpegload` and `pngload`) and `jpegload_buffer(fail: true)` all still returned `:ok`. I did not find why within the spike. Browsers show such a file the same way. |
| 1.5 kB PNG whose header claims 50,000 × 50,000 RGB | thumbnail **succeeds** (black) after **1.4 to 1.9 s**, libvips peak **325 to 566 MB**, RSS 723 MB | A real 50,000² PNG (7.3 MB of zeros) took 2.4 s and 548 MB. Ten of those at once would take a small server down. |
| PNG named `.jpg` | succeeds | libvips picks the loader by content, as `Techat.Uploads.FileType` does. |
| SVG named `.jpg` | **loads through librsvg**, an "untrusted" loader | `Vix.Vips.block_untrusted_set(true)` → `is not a known file format`. So does `VIPS_BLOCK_UNTRUSTED=1` in the OS environment and `Vix.Vips.allow_loaders([:jpeg, :png, :gif, :webp])`. All work on every target. |

Untrusted loaders in this build (`:untrusted` flag in
`Vix.Nif.nif_vips_operation_list/0`): `csvload`, `rawload`,
`svgload`, `vipsload` and their `_source`/`_buffer` forms. `image` does not
block them at start. Its `Image.Application` comment says so and points to
`block_untrusted_set/1`.

What `vix` and `image` offer: `block_untrusted_set/1`, `allow_loaders/1`
(read in `deps/vix/lib/vix/vips.ex`), `operation_block_set/2`, and cache and
concurrency limits (`cache_set_max_mem/1`, `concurrency_set/1`). **There is no
pixel limit** in libvips (sharp adds its own `limitInputPixels`). techat
already reads width and height from the header for PNG, JPEG, GIF and WebP
(`FileType.detect/1`), so it can refuse anything over, say, 50 MP before
libvips sees it.

**A separate OS process is practical.** In the release I started an Erlang
`:peer` with `connection: :standard_io`. That needs no distribution, so it
fits `RELEASE_DISTRIBUTION=none`. The peer used the release's own `erl`,
`start_clean` boot, `-boot_var RELEASE_LIB` and code path. It ran the
thumbnail in another OS pid. Halting that VM (`:erlang.halt(134)`) gave the
caller `{:exit, {:normal, ...}}` and left the main VM running:

```
peer started in 9779 ms, main os pid 95779
thumbnail in peer (os pid, w, h, bytes) 6687 ms incl. vix load: {"96054", 384, 512, 9370}
peer EXIT: :normal
main VM still alive: 95779
```

Those times are on this Mac at load 150. The peer would be started once,
kept warm and restarted when it dies, and in that case only `vix` would load
in the main VM, or none of it. It adds a second BEAM (a bare `eval` VM here had a max RSS of about
95 MB). It was tested on macOS only; `:peer` over stdio should work on Windows
but I did not run it. A cheaper middle ground is to call libvips from one
supervised worker with a queue of one or two. That limits concurrent memory,
but a crash still takes the VM.

## Without a native library

Thumbnails made in the browser: at upload the LiveView hook draws the image
to a canvas (`createImageBitmap` applies EXIF orientation by default),
encodes a 512-pixel JPEG or WebP, and uploads it beside the original. The
installed web app is the same browser code, so it behaves the same.

| #102 item | Browser covers it? |
|---|---|
| Thumbnails for the room list | **Yes** for uploads from techat's own pages, in all three shipping forms. |
| Orientation applied to pixels | Yes in the thumbnail (canvas output has no EXIF). The original still relies on the kept tag, which every current browser honours. |
| HEIC converted to JPEG | Only where the browser decodes HEIC (Safari) or the picker transcodes it (iOS with a restricted `accept`). Chrome and Firefox on Windows and Linux cannot. |
| Metadata stripped | Already done in Elixir (`Techat.Uploads.Metadata`); unchanged. |
| Backfill for old uploads | **No.** Old files would need a browser to visit them, or keep no thumbnail. |
| Agents uploading through the API and MCP (#148) | **No.** An agent sends one file, so it gets no thumbnail or the original is used. |
| A client that lies | **No.** The server cannot check that the "thumbnail" matches the original; a person could upload a different picture as the preview. The server would have to check at least the dimensions and type, and the preview could still differ. |

The browser route costs no native code and no new attack surface on the
server, but its result is untrusted and incomplete.

## Recommendation

Build #102 cut down:

1. **Add `vix` only**, not `image` (saves 2.3 MB and two thirds of the added
   module load). Say why in PLAN §4: precompiled on every target, MIT
   wrapper, LGPL libvips dynamically linked, about 22 MB.
2. **Thumbnails at upload, on the server**, for JPEG, PNG, GIF and WebP:
   `thumbnail` with pixel orientation, saved with `keep=none`. The original is
   served in the dialog and on Download. Old uploads are backfilled with a
   `techatctl` command, which works for agent uploads too.
3. **Limits before libvips:** refuse or skip thumbnails over a pixel budget
   (for example 50 MP) using `FileType`'s header dimensions. Call
   `Vix.Vips.allow_loaders([:jpeg, :png, :gif, :webp])` and
   `block_untrusted_set(true)` at start. Run thumbnailing in one supervised
   worker with a short queue. Treat a failure as "no thumbnail", never as a
   failed upload.
4. **Isolation:** start with the in-VM worker. A `:peer` thumbnailer is
   practical and was tested here; adopt it if the maintainer wants decoder
   crashes contained. It costs a second BEAM.
5. **HEIC:** keep refusing it on the server. Add an image picker with
   `accept="image/jpeg,image/png,image/gif,image/webp"` so iPhones send JPEG,
   and test that on a real iPhone. Drop "HEIC converted on upload" from #102,
   or leave it as a Docker-only follow-up costing +157 MB.
6. Keep the Elixir metadata stripping. libvips's `keep=none` can replace it
   for the types it re-encodes, but the originals are served as uploaded, so
   the Elixir path stays for them.

## What I could not run

- An iPhone upload through techat, so what Safari really sends is from the
  bug reports, not tested.
- The Tauri `.app`, the NSIS installer and the AppImage were not built. Sizes
  are from the release they copy in.
- The Docker arm64 build under QEMU, as the release workflow builds it. I
  built it natively instead.
- vix compiled against Debian's libvips (`PLATFORM_PROVIDED_LIBVIPS`).
- A real decoder crash. I simulated it with `:erlang.halt/2` in the peer.
- Why `fail_on` did not reject truncated input.
- Clean cold-start numbers on this Mac: it was at load 135 to 185.

## How it was run

- This Mac: `MIX_ENV=prod mix release` before and after adding the deps.
  The copies were run from a scratch folder with `env -i`. Probes:
  `spike/102-images/probe.exs` plus local variants for memory, `fail_on`
  and `:peer`.
- CI: `gh workflow run desktop.yml --ref spike/102-images` (the workflow has
  `workflow_dispatch`, so the PR stayed a draft throughout). Run
  [50956407596](https://github.com/Lipford-Dutch/techat/actions/runs/50956407596)
  covered releases on Linux, macOS and Windows plus Docker amd64 and arm64.
  The first Windows probe there failed only because `techat.bat`'s delayed
  expansion ate the `!` in `System.fetch_env!`. Run
  [50957850697](https://github.com/Lipford-Dutch/techat/actions/runs/50957850697)
  reran Windows. In it the Linux and macOS "failures" are the deliberate
  skip step. Run
  [50958348200](https://github.com/Lipford-Dutch/techat/actions/runs/50958348200)
  covered Debian libvips with libde265.

Sources on Safari and HEIC: [WebKit bug 239001](https://bugs.webkit.org/show_bug.cgi?id=239001),
[WebKit bug 303803](https://bugs.webkit.org/show_bug.cgi?id=303803),
[Apple forum 743049](https://developer.apple.com/forums/thread/743049),
[Apple forum 743037](https://developer.apple.com/forums/thread/743037),
[WordPress #62447](https://core.trac.wordpress.org/ticket/62447),
[WebKit bug 207088 (EXIF dropped on iOS transcode)](https://lists.webkit.org/pipermail/webkit-unassigned/2022-December/1075175.html).
