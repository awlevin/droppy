"""Prints the UDID of an iPhone simulator on the newest installed iOS runtime.

Prefers a "Pro" model (Dynamic Island, so Live Activity screenshots are meaningful)."""
import json, re, subprocess, sys

devices = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))["devices"]

def version(runtime):
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    return (int(m.group(1)), int(m.group(2))) if m else None

runtimes = sorted((v, r) for r in devices if (v := version(r)) and any(d["name"].startswith("iPhone") for d in devices[r]))
if not runtimes:
    sys.exit("No iPhone simulators installed")
ver, runtime = runtimes[-1]
phones = [d for d in devices[runtime] if d["name"].startswith("iPhone")]

def rank(d):
    name = d["name"]
    pro = " Pro" in name and "Max" not in name
    num = int(m.group(1)) if (m := re.search(r"iPhone (\d+)", name)) else 0
    return (pro, num)

best = max(phones, key=rank)
print(f"Using {best['name']} on iOS {ver[0]}.{ver[1]}", file=sys.stderr)
print(best["udid"])
