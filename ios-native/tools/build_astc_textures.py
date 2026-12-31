#!/usr/bin/env python3
"""Builds ASTC-compressed, fully mipmapped copies of the bundled textures.

Output: Emberline/Resources/Textures/<name>.etex next to each JPG/PNG source.
Format (little endian):
  magic   4 bytes  b'ETX1'
  width   u32
  height  u32
  levels  u32
  block   u32      ASTC block size (6 or 8, square)
  srgb    u32      1 for albedo maps
  then per level: byteCount u32 followed by the raw ASTC blocks (largest level first).
The runtime loader (EmberRender/TextureStreaming.swift) uploads the small levels first
and streams the large ones on a background queue. Requires astcenc (ARM) on PATH or
ASTCENC=/path/to/astcenc.
"""
import os, struct, subprocess, sys, tempfile
from PIL import Image

ROOT = os.path.join(os.path.dirname(__file__), "..", "Emberline", "Resources", "Textures")
ASTCENC = os.environ.get("ASTCENC", "astcenc")

def mip_chain(img):
    levels = [img]
    w, h = img.size
    while w > 4 or h > 4:
        w, h = max(1, w // 2), max(1, h // 2)
        levels.append(img.resize((w, h), Image.LANCZOS))
    return levels

def compress(level_img, block, srgb, tmp):
    src = os.path.join(tmp, "l.png"); dst = os.path.join(tmp, "l.astc")
    level_img.save(src)
    mode = "-cs" if srgb else "-cl"
    subprocess.run([ASTCENC, mode, src, dst, f"{block}x{block}", "-medium", "-silent"], check=True)
    data = open(dst, "rb").read()
    return data[16:]  # strip the 16-byte .astc header

def main():
    names = sorted(f for f in os.listdir(ROOT) if f.endswith((".jpg", ".png")))
    with tempfile.TemporaryDirectory() as tmp:
        for f in names:
            base = os.path.splitext(f)[0]
            srgb = base.endswith("_albedo")
            block = 6 if srgb else 8
            img = Image.open(os.path.join(ROOT, f)).convert("RGBA")
            levels = mip_chain(img)
            out = bytearray(b"ETX1")
            out += struct.pack("<5I", img.size[0], img.size[1], len(levels), block, 1 if srgb else 0)
            for lv in levels:
                blob = compress(lv, block, srgb, tmp)
                out += struct.pack("<I", len(blob)) + blob
            open(os.path.join(ROOT, base + ".etex"), "wb").write(out)
            print(f"{base}.etex  {img.size[0]}x{img.size[1]}  {len(levels)} levels  {len(out)//1024} KiB", flush=True)

if __name__ == "__main__":
    sys.exit(main())
