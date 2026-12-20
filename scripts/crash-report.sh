#!/bin/bash
# Xcode shuts down test simulators on completion. Use exported diagnostics
# instead of trying to stream logs from an already terminated process.
set -eu
out=$(mktemp -d)
xcrun xcresulttool export diagnostics --path "$1" --output-path "$out/reports" || true
xcrun xcresulttool get log --type console --path "$1" > "$out/console.log" || true
python3 - "$out" <<'PY'
from pathlib import Path
import sys, json, re
root = Path(sys.argv[1])
files = list(root.rglob("*"))
reports = [p for p in files if p.suffix in (".ips", ".crash") and "Tuba" in p.name]
print("Simulator reports",len(reports))
for path in reports[:6]:
    raw = path.read_text(errors="replace")
    if path.suffix == ".crash":
        for row in raw.splitlines():
            if re.match(r"^(Thread \d+ Crashed|Exception Type|Termination Reason|[0-9]+ +Tuba)",row):
                print(row[:260])
        continue
    try:
        obj = json.loads(raw.split("\n",1)[1])
    except (ValueError,IndexError):
        continue
    print("Exception",obj.get("exception"),str(obj.get("asi"))[:450])
    for t in obj.get("threads",[]):
        if t.get("triggered"):
            for f in t["frames"][:30]:
                print(obj["usedImages"][f["imageIndex"]].get("name"), f.get("symbol",f.get("imageOffset")))
for p in files:
    if p.suffix not in (".log",".txt") or not p.is_file() or p.stat().st_size > 30_000_000:
        continue
    lines = p.read_text(errors="replace").splitlines()
    matches = [s for s in lines if re.search(r"Fatal error|assertion failed|uncaught exception|dispatch_assert_queue|Swift runtime failure|swift_task_checkIsolated|Simultaneous accesses|Playback.swift:|Tuba\.debug\.dylib",s,re.I)]
    for line in matches[:15]:
        print(re.sub(r"https?://\S+","[URL]",line)[:340])
PY
