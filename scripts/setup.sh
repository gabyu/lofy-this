#!/bin/bash
# One-command setup: checks the tools, offers to install ffmpeg with Homebrew, builds the app.
# Usage: scripts/setup.sh [--check]     --check only reports, installs and builds nothing.
# It never installs anything without asking.
set -euo pipefail
cd "$(cd "$(dirname "$0")/.." && pwd)"
CHECK=0; [ "${1:-}" = "--check" ] && CHECK=1
ok(){ echo "  ok      $*"; }
bad(){ echo "  MISSING $*"; }
die(){ echo; echo "$*" >&2; exit 1; }

echo "Lofy This! setup"
[ "$(uname)" = "Darwin" ] || die "This app is macOS only."
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 14 ] || die "macOS 14 or newer is required (found $(sw_vers -productVersion))."
ok "macOS $(sw_vers -productVersion)"

command -v swift >/dev/null 2>&1 && swift --version >/dev/null 2>&1 \
  || die "Swift not found. Install Apple's tools with:  xcode-select --install   (or install Xcode), then run this again."
sv=$(swift --version 2>/dev/null | sed -n 's/.*Swift version \([0-9][0-9]*\).*/\1/p' | head -1)
[ "${sv:-0}" -ge 6 ] || die "Swift 6 or newer is required (Xcode 16 or newer)."
ok "Swift $sv"

find_tool(){ for p in /opt/homebrew/bin/$1 /usr/local/bin/$1 "$(command -v $1 2>/dev/null || true)"; do [ -x "$p" ] && { echo "$p"; return; }; done; }
FFMPEG=$(find_tool ffmpeg)
if [ -z "$FFMPEG" ] || [ -z "$(find_tool ffprobe)" ]; then
  bad "ffmpeg / ffprobe"
  command -v brew >/dev/null 2>&1 || die "Install Homebrew (https://brew.sh), then:  brew install ffmpeg"
  [ $CHECK = 1 ] && die "Run:  brew install ffmpeg"
  read -r -p "Install ffmpeg now with 'brew install ffmpeg'? [y/N] " a
  [ "$a" = "y" ] || [ "$a" = "Y" ] || die "Nothing installed. Run  brew install ffmpeg  when ready."
  brew install ffmpeg
  FFMPEG=$(find_tool ffmpeg)
fi
ok "ffmpeg at $FFMPEG"

enc=$("$FFMPEG" -hide_banner -encoders 2>/dev/null)
missing=0
for e in libx264 libx265 libsvtav1 aac_at; do
  if grep -q " $e " <<<"$enc"; then ok "encoder $e"; else bad "encoder $e"; missing=1; fi
done
[ $missing = 0 ] || die "This ffmpeg build lacks encoders the app needs. Homebrew's build has them: brew reinstall ffmpeg"
if grep -q libvmaf <<<"$("$FFMPEG" -hide_banner -filters 2>/dev/null)"; then ok "libvmaf (only used by scripts/benchmark.sh)"
else echo "  note    no libvmaf: the app works, only scripts/benchmark.sh needs it"; fi

[ $CHECK = 1 ] && { echo; echo "All good. Run scripts/setup.sh to build."; exit 0; }
echo; echo "Building..."
scripts/make-app.sh
echo; echo "Done. Open it with:"
echo "  open 'dist/Lofy This!.app'"
