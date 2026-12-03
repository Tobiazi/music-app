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


def main():
    wanted = [name for name in sys.argv[1].split(",") if name]
    runtimes = [r for r in json.loads(simctl("list", "runtimes", "-j"))["runtimes"]
                if r.get("isAvailable") and r.get("platform", r.get("name", "")).startswith("iOS")]
    if not runtimes:
        sys.exit("No iOS simulator runtime is installed.")
    runtime = max(runtimes, key=lambda r: [int(p) for p in r["version"].split(".")])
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
