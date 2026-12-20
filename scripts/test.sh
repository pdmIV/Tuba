#!/bin/bash
set -euo pipefail
DEVICE=$(xcrun simctl list -j devices available | python3 -c '
import json, sys
devices=json.load(sys.stdin)["devices"]
print(next(d["udid"] for k,v in devices.items() if "iOS-26-" in k for d in v if d["name"].startswith("iPhone")))
')
if [[ "${1:-}" == service ]]; then
  xcodebuild test-without-building -project Tuba.xcodeproj -scheme Tuba -derivedDataPath build \
    -destination "platform=iOS Simulator,id=$DEVICE" -parallel-testing-enabled NO \
    -only-testing:TubaTests/ServiceTests 2>&1 | grep -E 'Test Case|TEST |Executed|error:' | sed -E 's|https?://[^ ]+|[URL]|g'
  exit 0
fi
xcodebuild test -skip-testing:TubaTests/ServiceTests -project Tuba.xcodeproj -scheme Tuba -derivedDataPath build \
  -destination "platform=iOS Simulator,id=$DEVICE" -parallel-testing-enabled NO \
  -resultBundlePath build/Tests.xcresult 2>&1 | tee build/tests.log | grep -E 'error:|warning:|Test Case|TEST |[Ff]ailed|Executed' || {
    tail -60 build/tests.log
    exit 1
  }
