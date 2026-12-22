"""Copies the replay's screenshots out of the .xcresult bundle as small JPEGs,
named after the step, such as "0012 tap home > album 123.jpg".

Usage: python3 export_shots.py RESULT.xcresult OUT_DIR
"""
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def main():
    result, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as raw:
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
                        "--output-path", raw], check=True)
        manifest = json.loads((Path(raw) / "manifest.json").read_text())
        count = 0
        for test in manifest:
            for attachment in test.get("attachments", []):
                source = Path(raw) / attachment["exportedFileName"]
                name = attachment.get("suggestedHumanReadableName") or source.stem
                # XCTest adds "_0_<uuid>" to the names; drop it and unsafe characters.
                name = re.sub(r"_\d+_[0-9A-F-]{36}$", "", re.sub(r"\.[A-Za-z]+$", "", name))
                # Only the replay's own screenshots, which start with the step number.
                if not re.match(r"\d{4} ", name):
                    continue
                # Artifacts refuse " : < > | * ? in file names.
                name = name.replace(" > ", " - ").replace(" | ", " + ")
                name = re.sub(r"[^\w .+\[\]-]+", "_", name).strip()[:120]
                target = out / f"{name}.jpg"
                if source.suffix.lower() in (".png", ".jpg", ".jpeg", ".heic"):
                    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "70",
                                    "-Z", "1000", str(source), "--out", str(target)],
                                   check=True, capture_output=True)
                else:
                    shutil.copy(source, out / f"{name}{source.suffix}")
                count += 1
    print(f"Exported {count} attachments to {out}")


if __name__ == "__main__":
    main()
