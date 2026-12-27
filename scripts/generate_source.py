#!/usr/bin/env python3
"""Verify an unsigned IPA and update an AltStore/LiveContainer source JSON."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from urllib.parse import quote
import zipfile


DEFAULT_ICON_URL = (
    "https://raw.githubusercontent.com/{repo}/main/"
    "Tuba/Assets.xcassets/AppIcon.appiconset/Icon.png"
)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify_sha256_manifest(ipa_path: Path, manifest_path: Path) -> str:
    expected: dict[str, str] = {}
    for raw_line in manifest_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        match = re.match(r"^([0-9a-fA-F]{64})\s+\*?(.+)$", line)
        if not match:
            raise ValueError(f"Invalid SHA256.txt line: {raw_line!r}")
        expected[match.group(2).strip()] = match.group(1).lower()

    if ipa_path.name not in expected:
        raise ValueError(f"{ipa_path.name} not found in {manifest_path}")

    actual = sha256_file(ipa_path)
    if actual != expected[ipa_path.name]:
        raise ValueError(
            f"SHA-256 mismatch for {ipa_path.name}: "
            f"expected {expected[ipa_path.name]}, got {actual}"
        )
    return actual


def read_ipa_metadata(ipa_path: Path) -> dict[str, str]:
    with zipfile.ZipFile(ipa_path) as archive:
        if archive.testzip() is not None:
            raise ValueError(f"Corrupt ZIP entry inside {ipa_path.name}")
        plist_candidates = [
            name
            for name in archive.namelist()
            if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)
        ]
        if len(plist_candidates) != 1:
            raise ValueError(
                f"Expected exactly 1 app Info.plist in {ipa_path.name}, "
                f"found {plist_candidates}"
            )
        info = plistlib.loads(archive.read(plist_candidates[0]))

    bundle_id = str(info.get("CFBundleIdentifier", "")).strip()
    version = str(info.get("CFBundleShortVersionString", "")).strip()
    build_version = str(info.get("CFBundleVersion", "")).strip()
    display_name = str(
        info.get("CFBundleDisplayName") or info.get("CFBundleName") or "Tuba"
    ).strip()
    min_os = str(info.get("MinimumOSVersion", "")).strip()

    if not bundle_id or not version or not build_version:
        raise ValueError(
            "IPA Info.plist is missing CFBundleIdentifier, "
            "CFBundleShortVersionString, or CFBundleVersion"
        )

    return {
        "bundle_id": bundle_id,
        "name": display_name,
        "version": version,
        "build_version": build_version,
        "min_os": min_os,
    }


def version_sort_key(entry: dict) -> tuple:
    raw_version = str(entry.get("version", "0")).strip()
    if raw_version[:1] in {"v", "V"} and raw_version[1:2].isdigit():
        raw_version = raw_version[1:]
    parts = [p for p in re.split(r"[.\-_]", raw_version) if p]
    numeric_core: list[tuple[int, int, str]] = []
    for part in parts:
        if part.isdigit():
            numeric_core.append((0, int(part), ""))
        else:
            numeric_core.append((1, 0, part.lower()))

    raw_build = str(entry.get("buildVersion") or entry.get("buildNumber") or "0")
    build_key = (0, int(raw_build), "") if raw_build.isdigit() else (1, 0, raw_build)
    date_str = str(entry.get("date", ""))
    return (numeric_core, build_key, date_str)


def asset_name_from_url(url: str) -> str:
    return url.rsplit("/", 1)[-1].split("?", 1)[0]


def source_links(repo: str, sha: str, asset: str) -> str:
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("A full source commit is required")
    root = f"https://github.com/{repo}"
    return (
        f"- `{asset}` · [Source at `{sha}`]({root}/tree/{sha}) "
        f"· [Download ZIP]({root}/archive/{sha}.zip)"
    )


def add_revision(repo: str, version: dict) -> None:
    # Older feed entries included only a short commit in the first line.
    description = version.get("localizedDescription", "")
    sha = version.get("sourceRevision")
    if not sha:
        match = re.match(r"^Nightly build #\d+ \(([a-f0-9]{7,40})\)", description)
        if not match:
            raise ValueError("Missing source revision for retained nightly")
        sha = subprocess.check_output(
            ["git", "rev-parse", "--verify", match[1] + "^{commit}"], text=True
        ).strip()
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("Invalid source revision in nightly feed")
    version["sourceRevision"] = sha
    url = f"https://github.com/{repo}/tree/{sha}"
    version["sourceURL"] = url
    if url not in description:
        version["localizedDescription"] = f"{description}\n\nSource code: {url}"


def format_release_notes(
    run_number: str,
    sha: str,
    commit_message: str,
    run_url: str,
) -> str:
    short_sha = sha[:7] if sha else "unknown"
    lines = [f"Nightly build #{run_number} ({short_sha})"]
    cleaned = commit_message.strip()
    if cleaned:
        lines.extend(["", cleaned])
    if run_url:
        lines.extend(["", f"CI run: {run_url}"])
    return "\n".join(lines)


def build_source(
    *,
    repo: str,
    tag: str,
    ipa_path: Path,
    sha256_hex: str,
    metadata: dict[str, str],
    existing_source: dict | None,
    run_number: str,
    sha: str,
    commit_message: str,
    run_url: str,
    keep: int,
    date_iso: str,
) -> tuple[dict, bool, list[str]]:
    owner = repo.split("/", 1)[0]
    download_url = (
        f"https://github.com/{repo}/releases/download/"
        f"{quote(tag)}/{quote(ipa_path.name)}"
    )
    icon_url = DEFAULT_ICON_URL.format(repo=repo)

    new_version = {
        "version": metadata["version"],
        # AltStore / SideStore / LC-Source-Browser read `buildVersion`.
        "buildVersion": metadata["build_version"],
        # LiveContainer's native LCAltStoreSourcesView maps buildVersion to `buildNumber`.
        "buildNumber": metadata["build_version"],
        # Keep ISO-8601 without fractional seconds for LiveContainer's ISO8601DateFormatter.
        "date": date_iso,
        "localizedDescription": format_release_notes(
            run_number=run_number,
            sha=sha,
            commit_message=commit_message,
            run_url=run_url,
        ),
        "downloadURL": download_url,
        "sourceRevision": sha,
        "size": ipa_path.stat().st_size,
        "sha256": sha256_hex,
    }
    if metadata["min_os"]:
        new_version["minOSVersion"] = metadata["min_os"]

    previous_versions: list[dict] = []
    if existing_source:
        for app in existing_source.get("apps", []):
            if app.get("bundleIdentifier") == metadata["bundle_id"]:
                previous_versions = [
                    v
                    for v in app.get("versions", [])
                    if isinstance(v, dict) and v.get("downloadURL")
                ]
                break

    version_id = (new_version["version"], new_version["buildVersion"])
    merged = [
        v
        for v in previous_versions
        if (
            str(v.get("version", "")),
            str(v.get("buildVersion") or v.get("buildNumber") or ""),
        )
        != version_id
    ]
    merged.append(new_version)
    merged.sort(key=version_sort_key, reverse=True)
    kept_versions = merged[:keep]
    for entry in kept_versions:
        add_revision(repo, entry)

    should_upload_ipa = any(
        (
            str(v.get("version", "")),
            str(v.get("buildVersion") or v.get("buildNumber") or ""),
        )
        == version_id
        for v in kept_versions
    )
    kept_assets = [
        asset_name_from_url(str(v.get("downloadURL", "")))
        for v in kept_versions
        if v.get("downloadURL")
    ]

    latest = kept_versions[0]
    source = {
        "name": metadata["name"],
        "identifier": f"{metadata['bundle_id'].lower()}.source",
        "subtitle": "YouTube you control (nightly CI builds)",
        "description": (
            "Automated unsigned iOS builds of Tuba from main. "
            "Published only after Build device IPA and Unit tests pass."
        ),
        "iconURL": icon_url,
        "website": f"https://github.com/{repo}",
        "apps": [
            {
                "name": metadata["name"],
                "bundleIdentifier": metadata["bundle_id"],
                "developerName": owner,
                "subtitle": "YouTube you control (nightly CI build)",
                "localizedDescription": (
                    "Unsigned iOS 26+ builds of Tuba from main, "
                    "published only after Build device IPA and Unit tests pass."
                ),
                "iconURL": icon_url,
                "category": "entertainment",
                "beta": True,
                # Some installers display only the single-version app fields.
                # Always mirror the newest retained IPA, even on a late CI retry.
                "version": latest["version"],
                "versionDate": latest["date"],
                "versionDescription": latest["localizedDescription"],
                "downloadURL": latest["downloadURL"],
                "size": latest["size"],
                "versions": kept_versions,
            }
        ],
    }
    return source, should_upload_ipa, kept_assets


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True, help="owner/repo")
    parser.add_argument("--tag", default="nightly", help="Release tag name")
    parser.add_argument("--ipa", required=True, type=Path, help="Path to unsigned .ipa")
    parser.add_argument(
        "--sha256-file",
        required=True,
        type=Path,
        help="Path to SHA256.txt produced by scripts/build.sh",
    )
    parser.add_argument(
        "--existing",
        type=Path,
        help="Existing apps.json downloaded from the release (optional)",
    )
    parser.add_argument("--output", required=True, type=Path, help="Output apps.json")
    parser.add_argument(
        "--keep-assets-out",
        type=Path,
        help="Optional file listing .ipa asset filenames to keep (one per line)",
    )
    parser.add_argument(
        "--should-upload-out",
        type=Path,
        help="Optional file receiving 'true' or 'false' for whether to upload this IPA",
    )
    parser.add_argument("--run-number", required=True)
    parser.add_argument("--sha", required=True)
    parser.add_argument("--source-links-out", type=Path)
    parser.add_argument("--commit-message", default="")
    parser.add_argument("--run-url", default="")
    parser.add_argument("--keep", type=int, default=3)
    parser.add_argument(
        "--date",
        default="",
        help="Override ISO-8601 UTC timestamp (YYYY-MM-DDTHH:MM:SSZ)",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.keep < 1:
        raise ValueError("--keep must be at least 1")

    ipa_path = args.ipa.resolve()
    sha256_hex = verify_sha256_manifest(ipa_path, args.sha256_file.resolve())
    metadata = read_ipa_metadata(ipa_path)

    existing_source: dict | None = None
    if args.existing and args.existing.exists():
        loaded = json.loads(args.existing.read_text(encoding="utf-8"))
        if isinstance(loaded, dict):
            existing_source = loaded

    date_iso = args.date or datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    source, should_upload_ipa, kept_assets = build_source(
        repo=args.repo,
        tag=args.tag,
        ipa_path=ipa_path,
        sha256_hex=sha256_hex,
        metadata=metadata,
        existing_source=existing_source,
        run_number=args.run_number,
        sha=args.sha,
        commit_message=args.commit_message,
        run_url=args.run_url,
        keep=args.keep,
        date_iso=date_iso,
    )

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        json.dumps(source, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    if args.source_links_out:
        versions = source["apps"][0]["versions"]
        rows = [
            source_links(args.repo, v["sourceRevision"], asset_name_from_url(v["downloadURL"]))
            for v in versions
        ]
        args.source_links_out.write_text("\n".join(rows) + "\n", encoding="utf-8")
    if args.keep_assets_out:
        args.keep_assets_out.write_text(
            "\n".join(kept_assets) + ("\n" if kept_assets else ""),
            encoding="utf-8",
        )
    if args.should_upload_out:
        args.should_upload_out.write_text(
            "true\n" if should_upload_ipa else "false\n",
            encoding="utf-8",
        )

    print(
        f"Verified {ipa_path.name} ({sha256_hex[:12]}...) "
        f"-> {args.output} (upload={should_upload_ipa}, keep={kept_assets})"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
