#!/usr/bin/env python3
"""Converts a Mechvibes V2 "single" sound pack into a compact MechKeys per-key pack.

Keeps only the audio the pack actually uses (each key's press and release slice), packs the unique slices
back to back with short silent gaps, encodes them as mono MP3, and rewrites the timings to match.
Then decodes the result and checks every slice still lines up with the original.

Usage: python3 -I scripts/import_mechvibes.py <mechvibes-pack-dir> <out-dir> "<Display name>" "<Author>"
Writes <out-dir>/config.json (Mechvibes V2 format) and <out-dir>/sound.mp3.
"""
import json
import os
import struct
import subprocess
import sys
import tempfile
import wave

RATE = 44100
GAP_MS = 30
LEAD_MS = 50
BITRATE = "64k"


def decode_mono(path: str) -> list:
    """Decodes any audio file to mono 16-bit samples at RATE with ffmpeg."""
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "a.wav")
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", path, "-ac", "1", "-ar", str(RATE),
                        "-c:a", "pcm_s16le", out], check=True)
        w = wave.open(out)
        data = w.readframes(w.getnframes())
        return list(struct.unpack("<%dh" % (len(data) // 2), data))


def ms_to_i(ms: float) -> int:
    return int(round(ms * RATE / 1000))


def main(src: str, out: str, name: str, author: str) -> None:
    cfg = json.load(open(os.path.join(src, "config.json"), encoding="utf-8"))
    if cfg.get("definition_method", "single") != "single":
        sys.exit("only single-file packs are supported")
    defs = cfg.get("definitions") or cfg.get("defs")
    audio = decode_mono(os.path.join(src, cfg.get("audio_file") or cfg["sound"]))

    # Unique segments in first-use order, so identical slices are stored once.
    segments: list = []
    index: dict = {}
    for key in sorted(defs):
        for seg in defs[key].get("timing", [])[:2]:
            t = (float(seg[0]), float(seg[1]))
            if t not in index and t[1] > t[0]:
                index[t] = len(segments)
                segments.append(t)

    packed = [0] * ms_to_i(LEAD_MS)
    new_pos = []
    for a, b in segments:
        start = len(packed)
        packed += audio[ms_to_i(a):ms_to_i(b)]
        new_pos.append((start, len(packed)))
        packed += [0] * ms_to_i(GAP_MS)

    os.makedirs(out, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        wav = os.path.join(tmp, "packed.wav")
        w = wave.open(wav, "wb")
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(struct.pack("<%dh" % len(packed), *packed))
        w.close()
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", wav, "-c:a", "libmp3lame",
                        "-b:a", BITRATE, "-ac", "1", os.path.join(out, "sound.mp3")], check=True)

    to_ms = lambda i: round(i * 1000 / RATE, 2)
    new_defs = {}
    for key, v in defs.items():
        timing = []
        for seg in v.get("timing", [])[:2]:
            t = (float(seg[0]), float(seg[1]))
            if t in index:
                s, e = new_pos[index[t]]
                timing.append([to_ms(s), to_ms(e)])
        if timing:
            new_defs[key] = {"timing": timing}

    config = {
        "config_version": "2",
        "name": name,
        "author": author,
        "audio_file": "sound.mp3",
        "definition_method": "single",
        "source": f"Converted by MechKeys from the Mechvibes pack '{cfg.get('name', '')}' (MIT, github.com/hainguyents13/mechvibes)",
        "definitions": new_defs,
    }
    json.dump(config, open(os.path.join(out, "config.json"), "w", encoding="utf-8"), indent=1)

    # Verify alignment: decode the MP3 again and check each slice matches the original best at offset 0,
    # compared with the offsets a mishandled encoder delay would cause. (Quiet slices lose some fine noise
    # detail at this bitrate, so raw similarity is reported, not enforced.)
    check = decode_mono(os.path.join(out, "sound.mp3"))

    def corr(x, s):
        y = check[s:s + len(x)]
        if len(y) < len(x) or s < 0:
            return -1.0
        den = (sum(p * p for p in x) * sum(q * q for q in y)) ** 0.5 or 1
        return sum(p * q for p, q in zip(x, y)) / den

    misaligned, sims = [], []
    for (a, b), (s, e) in zip(segments, new_pos):
        x = audio[ms_to_i(a):ms_to_i(b)]
        c0 = corr(x, s)
        sims.append(c0)
        if any(corr(x, s + d) > c0 for d in (-1105, -576, -529, -64, 64, 529, 576, 1105)):
            misaligned.append((a, b))
    sims.sort()
    size = os.path.getsize(os.path.join(out, "sound.mp3"))
    print(f"{name}: {len(new_defs)} keys, {len(segments)} unique sounds, {len(packed) / RATE:.1f}s, {size // 1024} KB, "
          f"aligned {len(segments) - len(misaligned)}/{len(segments)}, similarity median {sims[len(sims) // 2]:.3f}")
    if misaligned:
        sys.exit(f"{len(misaligned)} slices are misaligned after encoding")

if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    main(*sys.argv[1:])
