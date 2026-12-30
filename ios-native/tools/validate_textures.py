#!/usr/bin/env python3
"""Checks the native EMBERLINE photoreal texture pack.

Verifies that every surface / detail set referenced by EmberRender Swift sources exists,
has the expected resolution and channels, that albedo maps are not flat, that normal maps
point mostly out of the surface with unit-ish vectors, and that ORM maps carry sensible
occlusion / roughness / metalness values. Also checks the credits table.

Run from the repository root:  python3 ios-native/tools/validate_textures.py
Requires Pillow and numpy.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
TEX = ROOT / "ios-native" / "Emberline" / "Resources" / "Textures"
SRC = ROOT / "ios-native" / "Packages" / "EmberRender" / "Sources" / "EmberRender"

WORLD_SIZE = 1024
DETAIL_SIZE = 512


def referenced_sets() -> tuple[set[str], set[str]]:
    world: set[str] = set()
    detail: set[str] = set()
    for path in sorted(SRC.glob("*.swift")):
        text = path.read_text()
        for name in re.findall(r'\bsurface\("([a-z_]+)"', text):
            world.add(name)
        for name in re.findall(r'\bdetail\("([a-z_]+)"', text):
            detail.add(name)
        for name in re.findall(r'textures\.detail\("([a-z_]+)"\)', text):
            detail.add(name)
        for name in re.findall(r'bundleImage\("([a-z_]+)_albedo"\)', text):
            world.add(name)
    # detail_* helpers route through surface("detail_<name>"), so remove those from world.
    for name in list(world):
        if name.startswith("detail_"):
            world.discard(name)
            detail.add(name[len("detail_"):])
    return world, detail


def load(path: Path) -> np.ndarray:
    with Image.open(path) as im:
        if im.mode != "RGB":
            raise AssertionError(f"{path.name}: mode {im.mode}, expected RGB")
        return np.asarray(im, dtype=np.float32) / 255.0


def check_set(prefix: str, size: int, errors: list[str]) -> None:
    albedo_p = TEX / f"{prefix}_albedo.jpg"
    normal_p = TEX / f"{prefix}_normal.jpg"
    orm_candidates = [TEX / f"{prefix}_orm.png", TEX / f"{prefix}_orm.jpg"]
    orm_p = next((p for p in orm_candidates if p.exists()), None)
    for p in (albedo_p, normal_p):
        if not p.exists():
            errors.append(f"missing {p.name}")
            return
    if orm_p is None:
        errors.append(f"missing {prefix}_orm.png/.jpg")
        return
    for p in (albedo_p, normal_p, orm_p):
        with Image.open(p) as im:
            if im.size != (size, size):
                errors.append(f"{p.name}: size {im.size}, expected {size}x{size}")
    albedo = load(albedo_p)
    normal = load(normal_p)
    orm = load(orm_p)

    # Albedo must carry detail (not a flat / blank fill). Detail sets are tintable maps, so
    # a fine weave such as cotton can have a low albedo spread (its normal / ORM carry relief).
    min_std = 0.004 if prefix.startswith("detail_") else 0.015
    if float(albedo.std()) < min_std:
        errors.append(f"{albedo_p.name}: near-flat albedo (std {albedo.std():.4f} < {min_std})")
    if prefix.startswith("detail_") and prefix != "detail_gunwood":
        spread = float(np.abs(albedo[..., 0] - albedo[..., 1]).max() + np.abs(albedo[..., 1] - albedo[..., 2]).max())
        if spread > 0.02:
            errors.append(f"{albedo_p.name}: tintable detail albedo is not grayscale (channel spread {spread:.3f})")

    # Normal map: mostly +Z, unit-ish, and not flat.
    n = normal * 2.0 - 1.0
    nz_mean = float(n[..., 2].mean())
    length_mean = float(np.linalg.norm(n, axis=-1).mean())
    xy_std = float(n[..., :2].std())
    if not (0.55 <= nz_mean <= 1.0):
        errors.append(f"{normal_p.name}: mean Z {nz_mean:.3f} outside [0.55, 1.0]")
    if not (0.70 <= length_mean <= 1.12):
        errors.append(f"{normal_p.name}: mean vector length {length_mean:.3f} outside [0.70, 1.12]")
    if xy_std < 0.004:
        errors.append(f"{normal_p.name}: normal map looks flat (xy std {xy_std:.4f})")

    # ORM: occlusion, roughness, metalness.
    ao_mean = float(orm[..., 0].mean())
    rough_mean = float(orm[..., 1].mean())
    metal_mean = float(orm[..., 2].mean())
    if ao_mean < 0.5:
        errors.append(f"{orm_p.name}: AO mean {ao_mean:.2f} too dark")
    if not (0.10 <= rough_mean <= 0.99):
        errors.append(f"{orm_p.name}: roughness mean {rough_mean:.2f} outside [0.10, 0.99]")
    if prefix.startswith("detail_"):
        metal_min, metal_max = float(orm[..., 2].min()), float(orm[..., 2].max())
        if prefix == "detail_metal":
            if metal_min < 0.99:
                errors.append(f"{orm_p.name}: detail_metal must be fully metallic (min {metal_min:.2f})")
        elif metal_max > 0.02:
            errors.append(f"{orm_p.name}: non-metal detail set has metalness (max {metal_max:.2f})")
        if prefix == "detail_gunwood" and metal_max > 0.02:
            errors.append(f"{orm_p.name}: gunwood must not be metallic (max {metal_max:.2f})")
    else:
        if float(orm[..., 2].mean()) > 0.04:
            errors.append(f"{orm_p.name}: non-metal world set has metalness (mean {float(orm[..., 2].mean()):.3f})")
    if prefix == "detail_paint" and not (0.24 <= rough_mean <= 0.36):
        errors.append(f"{orm_p.name}: paint roughness mean {rough_mean:.2f} outside [0.24, 0.36]")


def main() -> int:
    errors: list[str] = []
    world, detail = referenced_sets()
    print(f"world sets ({len(world)}): {', '.join(sorted(world))}")
    print(f"detail sets ({len(detail)}): {', '.join(sorted(detail))}")
    for name in sorted(world):
        check_set(name, WORLD_SIZE, errors)
    for name in sorted(detail):
        check_set(f"detail_{name}", DETAIL_SIZE, errors)

    # Every set must be listed in the credits table.
    credits = (TEX / "CREDITS.md").read_text() if (TEX / "CREDITS.md").exists() else ""
    if "Poly Haven" not in credits or "CC0" not in credits:
        errors.append("CREDITS.md missing Poly Haven / CC0 statement")
    for name in sorted(world):
        if f"| `{name}` |" not in credits:
            errors.append(f"CREDITS.md has no row for world set {name}")
    for name in sorted(detail):
        if f"| `detail_{name}` |" not in credits:
            errors.append(f"CREDITS.md has no row for detail set detail_{name}")

    if errors:
        print(f"FAILED ({len(errors)} problems):")
        for e in errors:
            print("  -", e)
        return 1
    print(f"OK: {len(world)} world sets x3 maps + {len(detail)} detail sets x3 maps validated, credits complete")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
