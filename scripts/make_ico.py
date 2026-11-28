#!/usr/bin/env python3
"""Packs Assets/icon.png into Assets/AppIcon.ico (PNG-compressed entries, Windows Vista+). macOS only: uses sips to resize."""
import os, struct, subprocess, sys, tempfile

src, out = (sys.argv[1:3] + [None, None])[:2]
src = src or "Assets/icon.png"
out = out or "Assets/AppIcon.ico"
sizes = [16, 20, 24, 32, 40, 48, 64, 256]
pngs = []
with tempfile.TemporaryDirectory() as tmp:
    for s in sizes:
        p = os.path.join(tmp, f"{s}.png")
        subprocess.run(["sips", "-z", str(s), str(s), src, "--out", p], check=True, capture_output=True)
        pngs.append(open(p, "rb").read())
offset = 6 + 16 * len(sizes)
header = struct.pack("<HHH", 0, 1, len(sizes))
entries, data = b"", b""
for s, png in zip(sizes, pngs):
    entries += struct.pack("<BBBBHHII", s % 256, s % 256, 0, 0, 1, 32, len(png), offset + len(data))
    data += png
open(out, "wb").write(header + entries + data)
print(f"wrote {out} ({len(sizes)} sizes)")
