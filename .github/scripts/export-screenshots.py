"""Exports screenshot attachments from an .xcresult bundle into readable file names.

usage: export-screenshots.py <bundle.xcresult> <output dir>"""
import json, os, shutil, subprocess, sys, tempfile

bundle, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
raw = tempfile.mkdtemp()
subprocess.check_call(["xcrun", "xcresulttool", "export", "attachments", "--path", bundle, "--output-path", raw])
manifest = json.load(open(os.path.join(raw, "manifest.json")))
count = 0
for test in manifest:
    test_name = test.get("testIdentifier", "test").split("/")[-1].replace("()", "")
    for att in test.get("attachments", []):
        src = os.path.join(raw, att["exportedFileName"])
        name = att.get("suggestedHumanReadableName") or att["exportedFileName"]
        # suggested names look like "drive-1-clear_0_<uuid>.png"; keep the readable part.
        stem, ext = os.path.splitext(name)
        stem = stem.split("_")[0]
        dst = os.path.join(out, f"{test_name}--{stem}{ext or '.png'}")
        i = 2
        while os.path.exists(dst):
            dst = os.path.join(out, f"{test_name}--{stem}-{i}{ext or '.png'}")
            i += 1
        shutil.copy(src, dst)
        count += 1
print(f"Exported {count} attachments to {out}")
