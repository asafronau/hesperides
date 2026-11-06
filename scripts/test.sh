#!/usr/bin/env bash
# Runs every automated test: VaultCore and AppCore (swift test), then the iOS UI tests on a
# simulator. Usage: scripts/test.sh [--no-ui] [--coverage]
#   SIMULATOR="iPhone 17 Pro" (a name or a UDID) picks the simulator for the UI tests.
#   Otherwise a booted iPhone simulator is used, or else one on the newest iOS.
set -euo pipefail
cd "$(dirname "$0")/.."

ui=1; coverage=""
for arg in "$@"; do
  case "$arg" in
    --no-ui) ui=0 ;;
    --coverage) coverage="--enable-code-coverage" ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

# Prints the UDID of the iPhone simulator to test on. (A destination by name alone only
# matches the newest iOS, which may not have that device.)
pick_simulator() {
  xcrun simctl list devices available -j | SIMULATOR="${SIMULATOR:-}" python3 -I -c '
import json, os, sys
devices = json.load(sys.stdin)["devices"]
def version(runtime): return [int(p) for p in runtime.rsplit(".iOS-", 1)[1].split("-")]
runtimes = sorted((r for r in devices if ".iOS-" in r), key=version, reverse=True)
wanted = os.environ["SIMULATOR"]
def matches(d): return (d["name"] == wanted or d["udid"] == wanted) if wanted else d["name"].startswith("iPhone")
candidates = [d for r in runtimes for d in devices[r] if matches(d)]
candidates.sort(key=lambda d: d["state"] != "Booted")  # stable: newest iOS first otherwise
print(candidates[0]["udid"] if candidates else "")
'
}

echo "==> VaultCore and AppCore"
swift test --package-path Packages/VaultCore $coverage

if [ "$ui" -eq 1 ]; then
  echo "==> iOS UI tests"
  simulator=$(pick_simulator)
  if [ -z "$simulator" ]; then
    echo "No matching iPhone simulator. Install one in Xcode, or set SIMULATOR." >&2
    exit 1
  fi
  command -v xcodegen >/dev/null && xcodegen generate -q
  xcodebuild -project Hesperides.xcodeproj -scheme Hesperides-iOS \
    -destination "platform=iOS Simulator,id=$simulator" \
    -derivedDataPath build/dd-test CODE_SIGNING_ALLOWED=NO test | grep -E "Test Case|error:|TEST (SUCCEEDED|FAILED)|Executed"
fi
