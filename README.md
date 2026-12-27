<img src="screenshots/icon.png" width="96" alt="">

# LOFY This

A small native macOS video compressor. Drop a film, pick a format, get a much smaller file, and listen to it being
squeezed. It uses your own `ffmpeg` (not bundled). Your films never leave your machine; the only network access is
the app asking GitHub whether a newer version exists.

**Status: early work in progress.** It works, but it has been tested on very few films. Keep your originals.

![LOFY This compressing a test clip, dark theme](screenshots/dark.png)

![The same screen, light theme](screenshots/light.png)

## Download

For Apple Silicon Macs with macOS 14 or newer.

1. Install `ffmpeg` with [Homebrew](https://brew.sh): `brew install ffmpeg`
2. Get `LOFY-This-x.y.z.zip` from the [latest release](https://github.com/gabyu/lofy-this/releases/latest), unzip it
   and move **LOFY This** to Applications.
3. The app is not notarised by Apple, so macOS blocks it the first time. Try to open it once, then go to
   System Settings, Privacy & Security, and click **Open Anyway**.

The app then checks for new versions by itself (or use **Check for Updates…** in its menu). Updates are signed, and
the app refuses a download whose signature does not match.

## Build it

You need macOS 14 or newer, Xcode 16 or newer (or the Command Line Tools with Swift 6), and [Homebrew](https://brew.sh).

```bash
git clone https://github.com/gabyu/lofy-this.git
cd lofy-this
scripts/setup.sh
open 'dist/LOFY This.app'
```

`scripts/setup.sh` checks your tools, asks before installing `ffmpeg`, and builds the app.
`scripts/setup.sh --check` only reports.

Stuck? Paste [BUILD_WITH_AI.md](BUILD_WITH_AI.md) into an AI coding assistant.

An app you build yourself opens normally.

## What it does

| Output | File name | Size target for a film |
|---|---|---|
| MP4 H.264 | `<name>.lofy.mp4` | 2.5 GB |
| MKV H.265 10-bit | `<name>.lofy.h265.mkv` | 2.0 GB |
| MKV AV1 | `<name>.lofy.av1.mkv` | 2.0 GB |

The sizes are for a two-hour film and follow the duration: a three-hour film gets one and a half times as much, a
one-hour film half. Anything larger than 1920x1080 (2K, 4K) is reduced to fit in 1080p; smaller pictures are never
enlarged.

- An MP4 source gives MP4 H.264; other sources let you choose.
- Audio and subtitle tracks are all kept unless you untick them (the "tracks" button). Audio is re-encoded to AAC
  without downmixing. MP4 cannot hold image subtitles, so those are left out there.
- Live graphs show real measurements: speed, bitrate, projected size, CPU cores, where the bits go along the film.
- Sound of compression: the film's own audio, muffled, following the part being encoded. It never changes the output.
  Mute it from the View menu (⌘⌥M).
- A dark and a light theme (⌘T).
- The source file is never modified. The output is written to a temporary `.part` file and renamed when complete.

## About the size target

The video bitrate is capped from the duration, the target and the other tracks, minus a safety margin. A cap is
**not a hard guarantee**, so the result is checked at the end. If it is over, "retry tighter" encodes again with a
lower cap, and replaces the first file only when the second one is complete.

## Known limits

- No HDR handling yet: check the colours of HDR sources.
- Default quality settings come from a very small benchmark.

## Command line

```bash
swift build
.build/debug/lofy probe  movie.mkv
.build/debug/lofy encode movie.mkv --format h265 [--slow] [--half] [--drop 2,3] [--guarantee]
```

`--drop` takes the track numbers shown by `probe`. `swift test` runs the tests (needs Xcode).

## Licence

[MIT](LICENSE). This covers the code here. `ffmpeg` and its encoders (x264 and x265 are GPL) are not included;
you install them yourself under their own licences. The app includes [Sparkle](https://sparkle-project.org) for
updates, under its MIT licence.
