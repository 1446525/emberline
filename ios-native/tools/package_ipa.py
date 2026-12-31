#!/usr/bin/env python3
"""Package a built .app bundle into an unsigned IPA that ESign can unzip.

macOS `zip` stores extra fields (timestamps, owner IDs) in every entry, and
ESign is reported to fail on valid IPAs that use data descriptors or an
oversized central directory. This script writes every entry with Python's
zipfile module: no extra fields, no data descriptors, CRC and sizes in each
local file header, Unix mode bits kept (the main executable stays 0755), key
bundle files first, and a central directory checked against 32 KiB.

Usage: package_ipa.py <Payload directory> <output.ipa>
Also writes <output.ipa>.sha256.
"""

import hashlib
import plistlib
import struct
import sys
import zipfile
from pathlib import Path

CENTRAL_DIRECTORY_LIMIT = 32768


def bundle_names(app: Path) -> tuple[str, str]:
    """Return (app directory name, executable name) for the bundle."""
    exe = app.name[: -len(".app")] if app.name.endswith(".app") else app.name
    try:
        info = plistlib.loads((app / "Info.plist").read_bytes())
        exe = info.get("CFBundleExecutable") or exe
    except Exception:
        pass
    return app.name, exe


def ordered_entries(payload: Path, app: Path, exe: str) -> list[Path]:
    """List directories and files with the key bundle files first."""
    base = payload.parent
    head = [
        payload,
        app,
        app / "Info.plist",
        app / exe,
        app / "PkgInfo",
    ]
    head = [p for p in head if p.exists()]
    seen = {p.relative_to(base).as_posix() for p in head}
    rest = [payload] + list(payload.rglob("*"))
    rest = sorted(
        (p for p in rest if p.relative_to(base).as_posix() not in seen),
        key=lambda p: (p.relative_to(base).as_posix().count("/"), p.relative_to(base).as_posix()),
    )
    return head + rest


def write_ipa(payload: Path, out: Path) -> dict:
    apps = sorted(p for p in payload.iterdir() if p.is_dir() and p.name.endswith(".app"))
    if len(apps) != 1:
        raise SystemExit(f"expected one .app in {payload}, found {len(apps)}")
    app = apps[0]
    _, exe = bundle_names(app)
    entries = ordered_entries(payload, app, exe)
    base = payload.parent

    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in entries:
            arcname = path.relative_to(base).as_posix()
            info = zipfile.ZipInfo.from_file(path, arcname, strict_timestamps=False)
            info.extra = b""
            info.comment = b""
            if path.is_dir():
                info.compress_type = zipfile.ZIP_STORED
                zf.writestr(info, b"")
            else:
                info.compress_type = zipfile.ZIP_DEFLATED
                with path.open("rb") as src, zf.open(info, "w") as dst:
                    while True:
                        chunk = src.read(1 << 20)
                        if not chunk:
                            break
                        dst.write(chunk)

    validate(out, app, exe)
    return {"entries": len(entries), "app": app.name, "exe": exe}


def validate(ipa: Path, app: Path, exe: str) -> None:
    """Check the archive features ESign is sensitive to."""
    data = ipa.read_bytes()
    eocd = data.rfind(b"PK\x05\x06")
    if eocd < 0 or eocd != len(data) - 22:
        raise SystemExit("IPA has no plain end-of-central-directory record")
    cd_size = struct.unpack_from("<I", data, eocd + 12)[0]
    if cd_size > CENTRAL_DIRECTORY_LIMIT:
        raise SystemExit(
            f"central directory is {cd_size} bytes, over the {CENTRAL_DIRECTORY_LIMIT}-byte ESign limit"
        )

    with zipfile.ZipFile(ipa) as zf:
        bad = zf.testzip()
        if bad is not None:
            raise SystemExit(f"corrupt entry: {bad}")
        names = set(zf.namelist())
        exe_name = f"{app.parent.name}/{app.name}/{exe}"
        if exe_name not in names or f"{app.parent.name}/{app.name}/Info.plist" not in names:
            raise SystemExit("IPA is missing Info.plist or the main executable")
        if (zf.getinfo(exe_name).external_attr >> 16) & 0o111 == 0:
            raise SystemExit("main executable lost its execute permission")
        for info in zf.infolist():
            if info.extra:
                raise SystemExit(f"{info.filename}: unexpected ZIP extra field")
            if info.is_dir():
                continue
            if info.flag_bits & 0x08:
                raise SystemExit(f"{info.filename}: uses a ZIP data descriptor")
            raw = ipa.open("rb")
            try:
                raw.seek(info.header_offset + 14)
                header = struct.unpack("<III", raw.read(12))
            finally:
                raw.close()
            if header != (info.CRC, info.compress_size, info.file_size):
                raise SystemExit(f"{info.filename}: local header CRC / sizes do not match")
    print(f"IPA ok: {len(names)} entries, central directory {cd_size} bytes")


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit("usage: package_ipa.py <Payload directory> <output.ipa>")
    payload = Path(sys.argv[1])
    out = Path(sys.argv[2])
    if not payload.is_dir():
        raise SystemExit(f"payload directory not found: {payload}")
    out.parent.mkdir(parents=True, exist_ok=True)
    summary = write_ipa(payload, out)
    digest = hashlib.sha256(out.read_bytes()).hexdigest()
    checksum = out.with_name(out.name + ".sha256")
    checksum.write_text(f"{digest}  {out.name}\n", encoding="utf-8")
    print(f"wrote {out} ({out.stat().st_size} bytes, {summary['entries']} entries)")
    print(f"sha256 {digest}")


if __name__ == "__main__":
    main()
