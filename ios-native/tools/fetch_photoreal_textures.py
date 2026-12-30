#!/usr/bin/env python3
"""Builds the native EMBERLINE photoreal texture pack from Poly Haven (CC0).

Downloads 1K PBR maps (albedo, OpenGL normal, ARM = AO / roughness / metalness) for
a fixed list of Poly Haven assets, then writes the files the iOS app bundles in
ios-native/Emberline/Resources/Textures:

  <name>_albedo.jpg, <name>_normal.jpg, <name>_orm.jpg        world surfaces (1024 px)
  detail_<name>_albedo.jpg, detail_<name>_normal.jpg,
  detail_<name>_orm.png                                       tintable detail maps (512 px)

Detail ORM maps are PNG so the metalness channel is exactly 0 or 1 (JPEG chroma would
leak values into it); world ORM maps are high-quality 4:4:4 JPEG.

Detail albedo maps are grayscale linear-luminance detail (mean ~0.92) so a per-draw
base colour tints them. Detail ORM maps keep the scanned occlusion and roughness; the
metalness channel is cleared for non-metals. `detail_paint` has its roughness rescaled
to a clear-coated car-paint range.

Requires Python 3.9+, Pillow and numpy:  pip install pillow numpy
Run from the repository root:            python3 ios-native/tools/fetch_photoreal_textures.py
"""
from __future__ import annotations

import argparse
import io
import json
import os
import sys
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
OUT_DIR = ROOT / "ios-native" / "Emberline" / "Resources" / "Textures"
USER_AGENT = "emberline-native-texture-pipeline/1.0"

# target name -> (Poly Haven asset id, real-world tile size in metres or None)
WORLD_SETS = {
    "asphalt": ("asphalt_02", 3.0),
    "sidewalk": ("concrete_pavement_02", None),
    "plaza": ("concrete_pavement_03", None),
    "ground": ("grass_ground", None),
    "lawn": ("leafy_grass", None),
    "concrete": ("concrete_wall_008", None),
    "brick": ("red_brick_03", 1.0),
    "stucco": ("white_stucco", None),
    "rooftile": ("clay_roof_tiles_02", None),
    "roofmetal": ("corrugated_iron_03", None),
    "wood": ("oak_wood_planks", None),
    "bark": ("pine_bark", None),
}

# target name -> (Poly Haven asset id, tintable?, keep colour albedo?, ORM rule)
# ORM rule: "source" keeps ARM, "noMetal" clears the blue channel, "paint" rescales roughness.
DETAIL_SETS = {
    "paint": ("blue_metal_plate", True, False, "paint"),
    "rubber": ("rubber_tiles", True, False, "noMetal"),
    "polymer": ("rubberized_track", True, False, "noMetal"),
    "fabric": ("denim_fabric", True, False, "noMetal"),
    "cotton": ("cotton_jersey", True, False, "noMetal"),
    "leather": ("brown_leather", True, False, "noMetal"),
    "metal": ("metal_plate_02", True, False, "forceMetal"),
    "gunwood": ("rosewood_veneer1", False, True, "noMetal"),
}

JPEG_QUALITY = {"albedo": 90, "normal": 92, "orm": 96}


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=120) as resp:
        return resp.read()


def fetch_json(url: str) -> dict:
    return json.loads(fetch(url).decode("utf-8"))


def cached(url: str, cache_dir: Path) -> bytes:
    name = url.rsplit("/", 1)[-1]
    path = cache_dir / name
    if not path.exists():
        data = fetch(url)
        cache_dir.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    return path.read_bytes()


def load_map(files: dict, key: str, cache: Path) -> Image.Image | None:
    entry = files.get(key)
    if not entry or "1k" not in entry or "jpg" not in entry["1k"]:
        return None
    data = cached(entry["1k"]["jpg"]["url"], cache)
    return Image.open(io.BytesIO(data)).convert("RGB")


def fit(img: Image.Image, size: int) -> Image.Image:
    if img.size == (size, size):
        return img
    return img.resize((size, size), Image.LANCZOS)


def srgb_to_linear(x: np.ndarray) -> np.ndarray:
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)


def linear_to_srgb(x: np.ndarray) -> np.ndarray:
    x = np.clip(x, 0.0, 1.0)
    return np.where(x <= 0.0031308, x * 12.92, 1.055 * np.power(x, 1.0 / 2.4) - 0.055)


def to_u8(x: np.ndarray) -> np.ndarray:
    return np.clip(np.rint(x * 255.0), 0, 255).astype(np.uint8)


def detail_albedo(src: Image.Image, size: int) -> Image.Image:
    """Grayscale luminance detail normalised in linear light to a mean of ~0.92."""
    a = np.asarray(fit(src, size), dtype=np.float32) / 255.0
    lum = 0.2126 * a[..., 0] + 0.7152 * a[..., 1] + 0.0722 * a[..., 2]
    lin = srgb_to_linear(lum)
    mean = float(lin.mean()) or 1.0
    out_lin = np.clip(0.92 * (lin / mean), 0.42, 1.0)
    gray = to_u8(linear_to_srgb(out_lin))
    return Image.fromarray(np.stack([gray, gray, gray], axis=-1), "RGB")


def build_orm(ao: Image.Image | None, rough: Image.Image | None, arm: Image.Image | None,
              size: int, rule: str) -> Image.Image:
    if arm is not None:
        arr = np.asarray(fit(arm, size), dtype=np.float32) / 255.0
    else:
        ao_arr = np.ones((size, size, 3), dtype=np.float32)
        r_arr = np.full((size, size, 3), 0.8, dtype=np.float32)
        if ao is not None:
            ao_arr = np.asarray(fit(ao, size), dtype=np.float32) / 255.0
        if rough is not None:
            r_arr = np.asarray(fit(rough, size), dtype=np.float32) / 255.0
        arr = np.zeros((size, size, 3), dtype=np.float32)
        arr[..., 0] = ao_arr[..., 0] if ao is not None else 1.0
        arr[..., 1] = r_arr[..., 0] if rough is not None else 0.8
        arr[..., 2] = 0.0
    if rule == "noMetal":
        arr[..., 2] = 0.0
    elif rule == "forceMetal":
        arr[..., 2] = 1.0
    elif rule == "paint":
        # Car paint: tight roughness variation around a clear-coated value.
        g = arr[..., 1]
        arr[..., 1] = np.clip(0.30 + (g - float(g.mean())) * 0.65, 0.14, 0.55)
        arr[..., 2] = 0.0
    return Image.fromarray(to_u8(arr), "RGB")


def save_jpg(img: Image.Image, path: Path, kind: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    # ORM packs data in channels: keep full chroma resolution (4:4:4) for ORM and normals.
    subsampling = 0 if kind in ("normal", "orm") else 2
    img.save(path, "JPEG", quality=JPEG_QUALITY[kind], subsampling=subsampling, optimize=True)


def save_png(img: Image.Image, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    img.save(path, "PNG", optimize=True)


def channel_means(img: Image.Image) -> tuple[float, float, float]:
    a = np.asarray(img, dtype=np.float32) / 255.0
    return (float(a[..., 0].mean()), float(a[..., 1].mean()), float(a[..., 2].mean()))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", default=os.environ.get("EMBERLINE_TEXTURE_CACHE", "/tmp/emberline-photoreal-cache"))
    ap.add_argument("--only", default="", help="comma-separated target names (default: all)")
    args = ap.parse_args()
    cache = Path(args.cache)
    only = {s for s in args.only.split(",") if s}

    info_cache: dict[str, dict] = {}
    files_cache: dict[str, dict] = {}
    credits: list[dict] = []

    def asset_info(asset_id: str) -> dict:
        if asset_id not in info_cache:
            info_cache[asset_id] = fetch_json(f"https://api.polyhaven.com/info/{asset_id}")
        return info_cache[asset_id]

    def asset_files(asset_id: str) -> dict:
        if asset_id not in files_cache:
            files_cache[asset_id] = fetch_json(f"https://api.polyhaven.com/files/{asset_id}")
        return files_cache[asset_id]

    def record(kind: str, target: str, asset_id: str, used: list[str]) -> None:
        info = asset_info(asset_id)
        credits.append({
            "kind": kind, "target": target, "asset_id": asset_id, "name": info.get("name", asset_id),
            "authors": ", ".join(info.get("authors", {}).keys()) or "Poly Haven",
            "dimensions": info.get("dimensions"), "maps": used,
        })

    for target, (asset_id, tile_m) in WORLD_SETS.items():
        if only and target not in only:
            continue
        files = asset_files(asset_id)
        albedo = load_map(files, "Diffuse", cache)
        normal = load_map(files, "nor_gl", cache)
        arm = load_map(files, "arm", cache)
        ao = load_map(files, "AO", cache)
        rough = load_map(files, "Rough", cache)
        if albedo is None:
            print(f"ERROR: {asset_id} has no Diffuse map", file=sys.stderr)
            return 1
        size = 1024
        save_jpg(fit(albedo, size), OUT_DIR / f"{target}_albedo.jpg", "albedo")
        if normal is not None:
            save_jpg(fit(normal, size), OUT_DIR / f"{target}_normal.jpg", "normal")
        orm = build_orm(ao, rough, arm, size, "source")
        save_jpg(orm, OUT_DIR / f"{target}_orm.jpg", "orm")
        dims = asset_info(asset_id).get("dimensions")
        used = ["Diffuse", "nor_gl", "arm" if arm is not None else "AO+Rough"]
        record("world", target, asset_id, used)
        print(f"world  {target:10s} <- {asset_id:24s} dims={dims} used={used} ormMean={tuple(round(v, 2) for v in channel_means(orm))}")

    for target, (asset_id, tintable, keep_colour, rule) in DETAIL_SETS.items():
        if only and target not in only:
            continue
        files = asset_files(asset_id)
        albedo = load_map(files, "Diffuse", cache)
        normal = load_map(files, "nor_gl", cache)
        arm = load_map(files, "arm", cache)
        ao = load_map(files, "AO", cache)
        rough = load_map(files, "Rough", cache)
        if albedo is None:
            print(f"ERROR: {asset_id} has no Diffuse map", file=sys.stderr)
            return 1
        size = 512
        if tintable:
            alb_out = detail_albedo(albedo, size)
        else:
            alb_out = fit(albedo, size)
        save_jpg(alb_out, OUT_DIR / f"detail_{target}_albedo.jpg", "albedo")
        if normal is not None:
            save_jpg(fit(normal, size), OUT_DIR / f"detail_{target}_normal.jpg", "normal")
        orm = build_orm(ao, rough, arm, size, rule)
        save_png(orm, OUT_DIR / f"detail_{target}_orm.png")
        stale = OUT_DIR / f"detail_{target}_orm.jpg"
        if stale.exists():
            stale.unlink()
        dims = asset_info(asset_id).get("dimensions")
        used = ["Diffuse" + (" (gray detail)" if tintable else ""), "nor_gl", "arm" if arm is not None else "AO+Rough"]
        record("detail", target, asset_id, used)
        print(f"detail {target:10s} <- {asset_id:24s} dims={dims} rule={rule} albMean={tuple(round(v, 2) for v in channel_means(alb_out))} ormMean={tuple(round(v, 2) for v in channel_means(orm))}")

    # Credits file (CC0 attribution, kept next to the textures and bundled with them).
    credit_path = OUT_DIR / "CREDITS.md"
    existing = credit_path.read_text() if credit_path.exists() else ""
    lines = [
        "# Photoreal texture credits",
        "",
        "All texture files in this folder are derived from CC0 (public domain) scans on [Poly Haven](https://polyhaven.com/).",
        "The world sets were resized to 1024 x 1024; detail sets to 512 x 512. Albedo, normal and ORM (AO / roughness / metalness)",
        "maps were generated by `ios-native/tools/fetch_photoreal_textures.py`. Detail albedo maps are grayscale so the renderer can tint them;",
        "detail ORM maps are PNG (exact metalness), world ORM maps are 4:4:4 JPEG at quality 96.",
        "",
        "| Bundle set | Poly Haven asset | Author(s) | Real tile size | Maps |",
        "|---|---|---|---|---|",
    ]
    for c in credits:
        d = c["dimensions"]
        dims = f"{d[0] / 1000:.2f} x {d[1] / 1000:.2f} m" if d else "-"
        prefix = "" if c["kind"] == "world" else "detail_"
        lines.append(f"| `{prefix}{c['target']}` | [{c['name']}](https://polyhaven.com/a/{c['asset_id']}) | {c['authors']} | {dims} | {', '.join(c['maps'])} |")
    lines.append("")
    if not existing or "Photoreal texture credits" not in existing:
        credit_path.write_text("\n".join(lines))
    else:
        # Merge: keep entries for sets fetched in earlier runs, replace rows for the current ones.
        old_rows = {}
        for line in existing.splitlines():
            if line.startswith("| `"):
                key = line.split("`")[1]
                old_rows[key] = line
        for line in lines:
            if line.startswith("| `"):
                old_rows[line.split("`")[1]] = line
        head = lines[:7]
        order = [("" if k == "world" else "detail_") + t for k, t in [(c["kind"], c["target"]) for c in []]]
        body = [old_rows[k] for k in old_rows]
        credit_path.write_text("\n".join(head + body + [""]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
