#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${1:-$ROOT/docs/screenshots}"
SHOWCASE="${2:-$ROOT/docs/showcase}"
WIDTH="${MACTV_SCREENSHOT_WIDTH:-1280}"
QUALITY="${MACTV_SCREENSHOT_QUALITY:-84}"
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

TMP_RAW="$(mktemp -d "${TMPDIR:-/tmp}/mactv-shots.XXXXXX")"
cleanup() { rm -rf "$TMP_RAW"; }
trap cleanup EXIT
mkdir -p "$OUT"

echo "==> Capturing zh-CN showcase screenshots"
"$APP" -AppleLanguages "(zh-Hans)" --ui-smoke --tv-layout --documentation-preview --showcase-dir "$SHOWCASE" --capture-readme-screenshots "$TMP_RAW"

echo "==> Capturing en showcase screenshot"
"$APP" -AppleLanguages "(en)" --ui-smoke --tv-layout --documentation-preview --showcase-dir "$SHOWCASE" --capture-readme-screenshots "$TMP_RAW"

echo "==> Optimizing screenshots to ${WIDTH}px JPEG (quality=${QUALITY}) into $OUT"
rm -f "$OUT"/*.png
for src in "$TMP_RAW"/*.png; do
  base="$(basename "$src" .png)"
  sips -s format jpeg -s formatOptions "$QUALITY" --resampleWidth "$WIDTH" "$src" --out "$OUT/$base.jpg" >/dev/null
done

ls -lh "$OUT"/*.jpg
echo "Done: README mock showcase screenshots refreshed."
