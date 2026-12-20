import os
from pathlib import Path
import plistlib
import subprocess
from zipfile import ZipFile

root = Path("build/pack")
app = root / "Payload/Tuba.app"
info = plistlib.loads((app / "Info.plist").read_bytes())
assert info["CFBundleIdentifier"] == "io.github.pdmiv.Tuba"
assert info["MinimumOSVersion"] == "26.0"
assert "audio" in info["UIBackgroundModes"]
assert info["CFBundleSupportedPlatforms"] == ["iPhoneOS"]
assert info["CFBundleVersion"] == os.environ.get("GITHUB_RUN_NUMBER", "1")
for f in app.rglob("*"):
    assert f.suffix.lower() not in {".p12", ".pem", ".mobileprovision", ".key"}
binary = str(app / info["CFBundleExecutable"])
assert "arm64" in subprocess.check_output(["lipo", "-archs", binary], text=True)
assert "platform IOS\n" in subprocess.check_output(["xcrun", "vtool", "-show-build", binary], text=True)
name = f"Tuba-{info['CFBundleShortVersionString']}-{info['CFBundleVersion']}-unsigned.ipa"
ipa = (Path("dist") / name).resolve()
subprocess.run(["zip", "-qry", str(ipa), "Payload"], cwd=root, check=True)
with ZipFile(ipa) as z:
    assert z.testzip() is None
    assert all(n.startswith("Payload/") for n in z.namelist())
    assert "Payload/Tuba.app/Tuba" in z.namelist()
print("Validated", name)
