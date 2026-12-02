"""Adds a Musa build to the SideStore source file (AltStore source format).

Usage:
  python3 update_source.py <source.json> --version 0.1.0 --build 7 \
      --ipa path/to/Musa.ipa --download-url https://... --keep 3

The newest version goes first, because SideStore compares the first entry
with the installed version. Only the newest `--keep` versions stay listed;
the caller deletes IPA files that are no longer listed. Prints the IPA file
names that are still listed, one per line.
"""
import argparse
import json
import os
from datetime import datetime, timezone
from pathlib import Path

REPO_RAW = "https://raw.githubusercontent.com/Tobiazi/musa-releases/main"

APP_TEMPLATE = {
    "name": "Musa",
    "bundleIdentifier": "io.github.tobiazi.musa",
    "developerName": "Tobiazi",
    "subtitle": "Tidal player that logs every play",
    "localizedDescription": "A personal Tidal player. Musa logs every play to its own server, so listening stats stay private.",
    "iconURL": f"{REPO_RAW}/icon.png",
    "tintColor": "5B2A9E",
    "category": "entertainment",
    "screenshots": [],
    "appPermissions": {"entitlements": [], "privacy": {}},
    "versions": [],
}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--ipa", type=Path, required=True)
    parser.add_argument("--download-url", required=True)
    parser.add_argument("--min-os", default="26.0")
    parser.add_argument("--notes", default="")
    parser.add_argument("--keep", type=int, default=3)
    args = parser.parse_args()

    if args.source.exists():
        source = json.loads(args.source.read_text())
    else:
        source = {
            "name": "Musa",
            "identifier": "io.github.tobiazi.musa.source",
            "sourceURL": f"{REPO_RAW}/source.json",
            "iconURL": f"{REPO_RAW}/icon.png",
            "apps": [],
            "news": [],
        }

    apps = source.setdefault("apps", [])
    app = next((a for a in apps if a.get("bundleIdentifier") == APP_TEMPLATE["bundleIdentifier"]), None)
    if app is None:
        app = json.loads(json.dumps(APP_TEMPLATE))
        apps.append(app)
    else:
        # Keep app-level fields current with this script, but keep the version list.
        versions = app.get("versions", [])
        app.clear()
        app.update(json.loads(json.dumps(APP_TEMPLATE)))
        app["versions"] = versions

    now = datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
    entry = {
        "version": args.version,
        "buildVersion": str(args.build),
        "date": now,
        "localizedDescription": args.notes or f"Musa {args.version} (build {args.build})",
        "downloadURL": args.download_url,
        "size": os.path.getsize(args.ipa),
        "minOSVersion": args.min_os,
    }
    versions = [v for v in app["versions"] if not (v["version"] == entry["version"] and v["buildVersion"] == entry["buildVersion"])]
    app["versions"] = [entry, *versions][: args.keep]

    # Older AltStore-based clients read these app-level fields instead of `versions`.
    newest = app["versions"][0]
    app["version"] = newest["version"]
    app["versionDate"] = newest["date"]
    app["versionDescription"] = newest["localizedDescription"]
    app["downloadURL"] = newest["downloadURL"]
    app["size"] = newest["size"]

    args.source.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n")
    for v in app["versions"]:
        print(v["downloadURL"].rsplit("/", 1)[-1])


if __name__ == "__main__":
    main()
