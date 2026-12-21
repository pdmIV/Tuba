#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 Replay/portable.py
mkdir -p .build/stem
objects=()
for source in Tuba/Snowball/FlowStem.c Tuba/Snowball/runtime/*.c Tuba/Snowball/src_c/*.c; do
    object=".build/stem/$(basename "$source" .c).o"
    cc -O2 -c "$source" -o "$object"
    objects+=("$object")
done
swiftc -swift-version 6 -parse-as-library -D FLOW_PORTABLE -O \
    -import-objc-header Tuba/Snowball/FlowStem.h \
    .build/Portable.swift Tuba/FlowText.swift Tuba/FlowAssembly.swift \
    Tuba/FlowRanking.swift Tuba/FlowMusic.swift Tuba/FlowPlan.swift \
    Tuba/FlowStorage.swift Tests/FlowReplay.swift Tests/FlowHomeReplay.swift \
    "${objects[@]}" -o .build/flow-replay
.build/flow-replay "$@"
