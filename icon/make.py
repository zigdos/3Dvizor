#!/usr/bin/env python3
# Needs rsvg-convert and Pillow
import io
import os
import struct
import subprocess

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
CUBE = "M12 3 L20 7.5 V16.5 L12 21 L4 16.5 V7.5 Z M4 7.5 L12 12 L20 7.5 M12 12 V21"


def svg(margin, cube, stroke):
    side = 24 - 2 * margin
    k = cube * side / 24
    at = 12 - 12 * k
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256" viewBox="0 0 24 24">'
            f'<path transform="translate({at:.3f} {at:.3f}) scale({k:.4f})" d="{CUBE}" fill="none" stroke="#3B8EEA" '
            f'stroke-width="{stroke}" stroke-linecap="round" stroke-linejoin="round"/></svg>\n')


def png(size, margin=0.5):
    cube, stroke = (1.15, 2) if size <= 32 else (1.18, 1.8) if size <= 48 else (1.2, 1.6)
    if size <= 32:
        margin = 0
    return subprocess.run(["rsvg-convert", "-w", str(size), "-h", str(size)], input=svg(margin, cube, stroke).encode(), capture_output=True, check=True).stdout


def dib(size):
    rgba = Image.open(io.BytesIO(png(size))).convert("RGBA").transpose(Image.Transpose.FLIP_TOP_BOTTOM)
    mask = bytes((size + 31) // 32 * 4 * size)
    return struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0, size * size * 4, 0, 0, 0, 0) + rgba.tobytes("raw", "BGRA") + mask


def ico(sizes):
    images = [(s, png(s) if s == 256 else dib(s)) for s in sizes]
    head, at = struct.pack("<HHH", 0, 1, len(images)), 6 + 16 * len(images)
    for s, d in images:
        head += struct.pack("<BBBBHHII", s % 256, s % 256, 0, 0, 1, 32, len(d), at)
        at += len(d)
    return head + b"".join(d for _, d in images)


def icns():
    kinds = {"icp4": 16, "icp5": 32, "ic11": 32, "ic12": 64, "ic07": 128, "ic13": 256, "ic08": 256, "ic14": 512, "ic09": 512, "ic10": 1024}
    body = b""
    for kind, size in kinds.items():
        d = png(size, 1.5)
        body += kind.encode() + struct.pack(">I", len(d) + 8) + d
    return b"icns" + struct.pack(">I", len(body) + 8) + body


for name, data in (("svg", svg(0.5, 1.2, 1.6).encode()), ("ico", ico([16, 24, 32, 48, 64, 128, 256])), ("icns", icns())):
    with open(os.path.join(HERE, "3Dvizor." + name), "wb") as f:
        f.write(data)
