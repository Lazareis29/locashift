#!/usr/bin/env python3
"""Draws LocaShift's 1024x1024 app icon (white map pin on purple) as a PNG.
Pure Python (no Pillow needed), so it runs on any Mac build machine."""
import struct
import sys
import zlib

S = 1024
PURPLE = (124, 77, 255)
WHITE = (255, 255, 255)
CX, CY, R = 512, 430, 230        # pin head
HOLE = 90                         # hole in the pin head
TIP_Y = 860                       # bottom tip of the pin
TOP_Y, HALF_W = 545, 200          # where the pin's point starts, and its half width there


def color(x, y):
    dx, dy = x - CX, y - CY
    d2 = dx * dx + dy * dy
    if d2 <= HOLE * HOLE:
        return PURPLE
    if d2 <= R * R:
        return WHITE
    if TOP_Y <= y <= TIP_Y and abs(x - CX) <= HALF_W * (TIP_Y - y) / (TIP_Y - TOP_Y):
        return WHITE
    return PURPLE


def main(path):
    rows = bytearray()
    for y in range(S):
        rows.append(0)  # PNG filter: none
        for x in range(S):
            rows.extend(color(x + 0.5, y + 0.5))

    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", S, S, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(rows), 9))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def build_native_if_missing():
    """On GitHub Actions, build LocaShift's Rust library (idevice + WireGuard
    loopback) if the workflow hasn't already. Keeps older workflows working."""
    import os
    import subprocess
    if os.environ.get("GITHUB_ACTIONS") != "true":
        return
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.abspath(os.path.join(here, "..", ".."))
    lib = os.path.join(root, "ios", "LocaShift", "idevice", "liblocashift_native.a")
    if os.path.exists(lib):
        return
    print("Building LocaShift native library...", flush=True)
    subprocess.run(["bash", os.path.join(here, "build_native.sh")], cwd=root, check=True)


if __name__ == "__main__":
    main(sys.argv[1])
    build_native_if_missing()
