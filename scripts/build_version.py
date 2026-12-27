"""Derive numeric iOS versions without editing the checkout or creating CI commits."""

import os
from pathlib import Path
import re
import subprocess


VERSION = r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"


def marketing_version(base, ref, run, tags=()):
    if ref.startswith("refs/tags/v"):
        tag = ref.removeprefix("refs/tags/v")
        if not re.fullmatch(VERSION, tag):
            raise ValueError("Stable release tags must use vMAJOR.MINOR.PATCH")
        return tag
    if not run:
        return base
    if not re.fullmatch(r"[1-9][0-9]*", run):
        raise ValueError("Invalid workflow run number")

    # Advance the release line automatically once a stable tag is on this branch.
    versions = [tuple(map(int, base.split(".")))]
    for tag in tags:
        match = re.fullmatch("v" + VERSION, tag)
        if match:
            versions.append(tuple(map(int, match.groups())))
    major, minor, patch = max(versions)
    return f"{major}.{minor}.{patch + int(run)}"


def current_version():
    spec = Path("project.yml").read_text(encoding="utf-8")
    match = re.search(r'^\s*MARKETING_VERSION:\s*"(' + VERSION + r')"\s*$', spec, re.M)
    if not match:
        raise ValueError("Expected a numeric MARKETING_VERSION in project.yml")
    run = os.getenv("GITHUB_RUN_NUMBER")
    tags = subprocess.check_output(
        ["git", "tag", "--merged", "HEAD", "--list", "v*"], text=True
    ).splitlines() if run else []
    return marketing_version(match[1], os.getenv("GITHUB_REF", ""), run, tags)


if __name__ == "__main__":
    print(current_version())
