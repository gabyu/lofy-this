# Restore

Prerequisites: Xcode 16 or newer, Homebrew, `brew install ffmpeg`.
Secrets: none. Nothing lives outside the folder.
Local-only files git does not carry: `benchmark/local/` (your own film excerpts for benchmarking), `fixtures/local/`.
Check: `swift build && swift test` pass; `.build/debug/lofy probe <any video>` prints streams.

## Quick rebuild
After cloning or restoring the folder: `scripts/setup.sh` (checks tools and ffmpeg, builds the app).

## Releasing
Only the maintainer can release: updates are signed with a private Sparkle key that is not in this repository.
A fork must create its own key (`generate_keys`) and change the feed address and public key in `scripts/make-app.sh`.
