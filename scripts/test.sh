#!/bin/bash
set -euo pipefail

MODE="${1:-all}"

ensure_project() {
  if [[ ! -d Tuba.xcodeproj ]]; then
    mkdir -p build Generated
    xcodegen generate
    mkdir -p Tuba.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
    cp Package.resolved Tuba.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
  fi
}

DEVICE=$(xcrun simctl list -j devices available | python3 -c '
import json, sys
devices=json.load(sys.stdin)["devices"]
print(next(d["udid"] for k,v in devices.items() if "iOS-26-" in k for d in v if d["name"].startswith("iPhone")))
')

if [[ "$MODE" == service ]]; then
  set +e
  xcodebuild test-without-building -project Tuba.xcodeproj -scheme Tuba -derivedDataPath build \
    -destination "platform=iOS Simulator,id=$DEVICE" -parallel-testing-enabled NO \
    -only-testing:TubaTests/ServiceTests 2>&1 | grep -E 'Test Case|TEST |Executed|error:' | sed -E 's|https?://[^ ]+|[URL]|g'
  result=${PIPESTATUS[0]}
  if [[ "$result" != 0 ]]; then
    echo "::warning::A public service check failed. See the service test results above."
    echo 'Public service tests failed. Check the service test log before relying on native playback.' >> "$GITHUB_STEP_SUMMARY"
  fi
  exit "$result"
fi

ensure_project
mkdir -p build
rm -rf build/Tests.xcresult

# Start booting the simulator while xcodebuild compiles test bundles.
xcrun simctl boot "$DEVICE" >/dev/null 2>&1 || true

TEST_ARGS=()
case "$MODE" in
  unit)
    TEST_ARGS=(-only-testing:TubaTests -skip-testing:TubaTests/ServiceTests)
    ;;
  ui)
    SHARD="${2:-1}"
    TOTAL="${3:-1}"
    while IFS= read -r arg; do
      [[ -n "$arg" ]] && TEST_ARGS+=("$arg")
    done < <(python3 - "$SHARD" "$TOTAL" <<'PY'
import re, sys
shard, total = int(sys.argv[1]), int(sys.argv[2])
if shard < 1 or total < 1 or shard > total:
    raise SystemExit(f"Invalid shard {shard}/{total}")
with open("UITests/TubaUITests.swift", encoding="utf-8") as handle:
    names = sorted(re.findall(r"func\s+(test[A-Za-z0-9_]+)\s*\(", handle.read()))
for index, name in enumerate(names):
    if index % total == shard - 1:
        print(f"-only-testing:TubaUITests/TubaUITests/{name}")
PY
)
    if [[ ${#TEST_ARGS[@]} -eq 0 ]]; then
      echo "No UI tests selected for shard $SHARD/$TOTAL"
      exit 1
    fi
    TEST_ARGS+=(-retry-tests-on-failure -test-iterations 2)
    ;;
  all)
    TEST_ARGS=(-skip-testing:TubaTests/ServiceTests -retry-tests-on-failure -test-iterations 2)
    ;;
  *)
    echo "Unknown test mode: $MODE"
    exit 1
    ;;
esac

echo "Running test mode '$MODE' on simulator $DEVICE (${TEST_ARGS[*]})"
xcodebuild test "${TEST_ARGS[@]}" \
  -project Tuba.xcodeproj -scheme Tuba -derivedDataPath build \
  -destination "platform=iOS Simulator,id=$DEVICE" -parallel-testing-enabled NO \
  -resultBundlePath build/Tests.xcresult 2>&1 | tee build/tests.log | grep -E 'error:|warning:|Test Case|TEST |[Ff]ailed|Executed' || {
    tail -30 build/tests.log
    bash scripts/crash-report.sh build/Tests.xcresult || true
    exit 1
  }
