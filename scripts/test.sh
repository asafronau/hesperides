#!/usr/bin/env bash
# Runs every automated test: VaultCore and AppCore (swift test), then the iOS UI tests on a
# simulator. Usage: scripts/test.sh [--no-ui] [--coverage]
#   SIMULATOR="iPhone 17 Pro" picks the simulator for the UI tests.
set -euo pipefail
cd "$(dirname "$0")/.."

ui=1; coverage=()
for arg in "$@"; do
  case "$arg" in
    --no-ui) ui=0 ;;
    --coverage) coverage=(--enable-code-coverage) ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

echo "==> VaultCore and AppCore"
swift test --package-path Packages/VaultCore "${coverage[@]}"

if [ "$ui" -eq 1 ]; then
  echo "==> iOS UI tests"
  command -v xcodegen >/dev/null && xcodegen generate -q
  xcodebuild -project Hesperides.xcodeproj -scheme Hesperides-iOS \
    -destination "platform=iOS Simulator,name=${SIMULATOR:-iPhone 17 Pro}" \
    -derivedDataPath build/dd-test CODE_SIGNING_ALLOWED=NO test | grep -E "Test Case|error:|TEST (SUCCEEDED|FAILED)|Executed"
fi
