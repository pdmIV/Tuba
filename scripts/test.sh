#!/bin/bash
set -euo pipefail
DEVICE=$(xcrun simctl list -j devices available | python3 -c '
import json, sys
devices=json.load(sys.stdin)["devices"]
print(next(d["udid"] for k,v in devices.items() if "iOS-26-" in k for d in v if d["name"].startswith("iPhone")))
')
if [[ "${1:-}" == service ]]; then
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
xcodebuild test -skip-testing:TubaTests/ServiceTests -project Tuba.xcodeproj -scheme Tuba -derivedDataPath build \
  -destination "platform=iOS Simulator,id=$DEVICE" -parallel-testing-enabled NO \
  -resultBundlePath build/Tests.xcresult 2>&1 | tee build/tests.log | grep -E 'error:|warning:|Test Case|TEST |[Ff]ailed|Executed' || {
    tail -30 build/tests.log
    bash scripts/crash-report.sh build/Tests.xcresult || true
    exit 1
  }
