#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

MODE="full"
RUN_LIVE=0
for arg in "$@"; do
  case "$arg" in
    --quick) MODE="quick" ;;
    --full) MODE="full" ;;
    --live) RUN_LIVE=1 ;;
    -h|--help)
      echo "Usage: bash tools/check/ci-local.sh [--quick|--full] [--live]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

cd "$ROOT"

if ! command -v node >/dev/null 2>&1 || ! command -v npm >/dev/null 2>&1; then
  echo "ERROR: node/npm not found in PATH. Install Node 22+ before pushing." >&2
  exit 1
fi

echo "==> [1/5] TypeScript integration check"
npm --prefix tools run check:integrations

echo "==> [2/5] JavaScript integration contract tests"
npm --prefix tools run test:integrations

echo "==> [3/5] Swift tests ($MODE)"
if [[ "$MODE" == "quick" ]]; then
  bash tools/check/test.sh --filter "PluginTests|PluginRequestHeadersTests|QuarkSessionRefreshTests|MediaSessionApprovalStoreTests|NativeMediaSessionTests|LibraryBrowseTests|PlaybackVolumeTests|FragmentedMediaIndexTests|HLSPlaylistRewriterTests|RemotePlaybackTests"
else
  bash tools/check/test.sh --no-parallel
fi

echo "==> [4/5] Source release and runtime material checks"
ruby tools/check/test-source-release.rb
ruby tools/check/test-native-runtime-materials.rb
ruby tools/check/test-preview-artifacts.rb
ruby tools/check/test-release-version.rb
ruby tools/check/check-source-release.rb

echo "==> [5/5] Ruby syntax check"
while IFS= read -r -d '' path; do
  ruby -c "$path" >/dev/null
done < <(find tools -name '*.rb' -print0)

if [[ "$RUN_LIVE" == "1" ]]; then
  echo "==> [LIVE] Bilibili & Quark live read-only contract probe"
  ruby tools/check/probe-live-integrations.rb
fi

echo "ALL LOCAL CI CHECKS PASSED ($MODE)."
