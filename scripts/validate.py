import json
import os
from pathlib import Path
import plistlib
import subprocess
from zipfile import ZipFile

from build_version import current_version
from generate_source import source_links

root = Path("build/pack")
app = root / "Payload/Tuba.app"
info = plistlib.loads((app / "Info.plist").read_bytes())
assert info["CFBundleIdentifier"] == "io.github.pdmiv.Tuba"
assert info["MinimumOSVersion"] == "26.0"
assert "audio" in info["UIBackgroundModes"]
assert info["CFBundleSupportedPlatforms"] == ["iPhoneOS"]
assert info["CFBundleShortVersionString"] == current_version()
assert info["CFBundleVersion"] == os.environ.get("GITHUB_RUN_NUMBER", "1")
for notice in ("Flow-License.txt", "YouTubeKit-License.txt", "Snowball-License.txt"):
    assert (app / notice).read_text(encoding="utf-8").strip(), f"Missing license: {notice}"

# Record the actual checkout, including for annotated release tags.
repo = os.environ.get("GITHUB_REPOSITORY", "pdmIV/Tuba")
sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
tree = f"https://github.com/{repo}/tree/{sha}"
if os.environ.get("GITHUB_ACTIONS") == "true":
    info["TubaSourceURL"] = tree
    (app / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))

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
pins = json.loads(Path("Package.resolved").read_text(encoding="utf-8"))["pins"]
links = [
    "## Corresponding source",
    "",
    source_links(repo, sha, name),
    f"- [Build instructions]({tree}#build-and-test) · [GPL-3.0-only]({tree}/LICENSE) "
    f"· [Third-party notices]({tree}/THIRD_PARTY_NOTICES.md)",
]
for pin in pins:
    url = pin["location"].removesuffix(".git")
    links.append(f"- [{pin['identity']} source]({url}/archive/{pin['state']['revision']}.zip)")
Path("dist/SOURCE.md").write_text("\n".join(links) + "\n", encoding="utf-8")
print("Validated", name)
