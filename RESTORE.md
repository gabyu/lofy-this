# Restore

Prerequisites: Xcode 16 or newer, Homebrew, `brew install ffmpeg`.
Secrets: none. Nothing lives outside the folder.
Local-only files git does not carry: `benchmark/local/` (your own film excerpts for benchmarking), `fixtures/local/`.
Check: `swift build && swift test` pass; `.build/debug/lofy probe <any video>` prints streams.

## Quick rebuild
After cloning or restoring the folder: `scripts/setup.sh` (checks tools and ffmpeg, builds the app).
