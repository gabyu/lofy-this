#!/bin/bash
# Builds the downloadable app and its update feed into dist/release/. Publishes nothing.
# Needs the private update key in the login Keychain (account "lofy-this"). See RESTORE.md.
# Run from a clean checkout of what is being released, after raising both lines of VERSION.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
VERSION="$(sed -n 1p VERSION)"
scripts/make-app.sh
OUT="dist/release"; rm -rf "$OUT"; mkdir -p "$OUT"
ditto -c -k --sequesterRsrc --keepParent "dist/LOFY This.app" "$OUT/LOFY-This-$VERSION.zip"
.build-ui/artifacts/sparkle/Sparkle/bin/generate_appcast --account lofy-this \
  --download-url-prefix "https://github.com/gabyu/lofy-this/releases/download/v$VERSION/" "$OUT"
ls -l "$OUT"
echo "Publish with: gh release create v$VERSION \"$OUT/LOFY-This-$VERSION.zip\" \"$OUT/appcast.xml\""
