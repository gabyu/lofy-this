# Build Lofy This! with an AI assistant

Open this folder in Claude Code (or another coding assistant that can run commands) and paste the prompt below.

---

Help me build and run "Lofy This!", the macOS app in this folder. Work step by step and explain in plain words.

1. Read `README.md` and `scripts/setup.sh` first.
2. Run `scripts/setup.sh --check` and explain what is missing, if anything.
3. Ask me before installing anything or running anything with `sudo`. Give me the command to run myself for `sudo`.
4. Run `scripts/setup.sh`, then `open 'dist/Lofy This!.app'` (single quotes matter in zsh).
5. If the build fails, show me the first real error, find its cause, and propose a fix before editing any file.
6. To check the engine without touching my films: run `scripts/make-test-clip.sh`, then
   `swift build && .build/debug/lofy encode benchmark/local/synth-varied.mkv --format h265`.

Do not send any of my files or file names anywhere. Do not add dependencies.
