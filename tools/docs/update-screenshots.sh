#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${1:-$ROOT/docs/screenshots}"
SHOWCASE="${2:-$ROOT/docs/showcase}"
APP="${MACTV_APP_BINARY:-$ROOT/dist/MacTV.app/Contents/MacOS/MTV}"

if [[ ! -x "$APP" ]]; then
  APP="/Applications/MacTV.app/Contents/MacOS/MTV"
fi
if [[ ! -x "$APP" ]]; then
  echo "ERROR: Built MacTV binary not found. Run build-app.sh first." >&2
  exit 1
fi
if [[ ! -f "$SHOWCASE/manifest.json" ]]; then
  echo "ERROR: Showcase manifest not found at $SHOWCASE/manifest.json" >&2
  exit 1
fi

mkdir -p "$OUT"

echo "==> Capturing zh-CN showcase screenshots into $OUT"
"$APP" -AppleLanguages "(zh-Hans)" --ui-smoke --tv-layout --documentation-preview --showcase-dir "$SHOWCASE" --capture-readme-screenshots "$OUT"

echo "==> Capturing en showcase screenshot into $OUT"
"$APP" -AppleLanguages "(en)" --ui-smoke --tv-layout --documentation-preview --showcase-dir "$SHOWCASE" --capture-readme-screenshots "$OUT"

ls -lh "$OUT"/*.png
echo "Done: README mock showcase screenshots refreshed."
