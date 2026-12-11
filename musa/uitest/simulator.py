"""Creates and boots a simulator for the replay, on the newest iOS runtime.

Takes the device names from prepare.py's DEVICE_CANDIDATES, best first, and
prints SIM_UDID=... for $GITHUB_ENV.

Usage: python3 simulator.py "iPhone 13,iPhone 14,iPhone 16e"
"""
import json
import subprocess
import sys


def simctl(*args):
    return subprocess.run(["xcrun", "simctl", *args], check=True, capture_output=True, text=True).stdout


def version(text):
    return [int(part) for part in text.split(".") if part.isdigit()]


def main():
    wanted = [name for name in sys.argv[1].split(",") if name]
    runtimes = [r for r in json.loads(simctl("list", "runtimes", "-j"))["runtimes"]
                if r.get("isAvailable") and r.get("platform", r.get("name", "")).startswith("iOS")]
    # Not a runtime newer than the selected Xcode's SDK, such as a beta.
    sdk = subprocess.run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"],
                         capture_output=True, text=True).stdout.strip()
    if sdk:
        runtimes = [r for r in runtimes if version(r["version"])[:2] <= version(sdk)[:2]]
    if not runtimes:
        sys.exit("No iOS simulator runtime is installed.")
    runtime = max(runtimes, key=lambda r: version(r["version"]))
    supported = {t["name"]: t["identifier"] for t in runtime.get("supportedDeviceTypes", [])}
    name = next((n for n in wanted if n in supported), None)
    if name is None:
        name = next((n for n in supported if n.startswith("iPhone")), None)
    if name is None:
        sys.exit(f"iOS {runtime['version']} has no iPhone simulator.")
    udid = simctl("create", "Musa replay", supported[name], runtime["identifier"]).strip()
    simctl("boot", udid)
    subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True, capture_output=True)
    print(f"Booted {name} on iOS {runtime['version']}", file=sys.stderr)
    print(f"SIM_UDID={udid}")
    print(f"SIM_NAME={name}")


if __name__ == "__main__":
    main()
