#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Write the site logos in docs/images/sites/ from a pinned Vapor UI source release.

Each logo comes from the shared brand marks (https://github.com/vaportown/vapor-ui#brand-marks)
and sits on a light tile, so dark logos stay visible on GitHub's dark theme.

Run with no arguments to download the release, verify its hash, and rewrite the tiles.
Run with --check to verify the tiles offline against docs/images/sites/marks.json.
"""

import hashlib
import io
import json
import pathlib
import re
import shutil
import sys
import tarfile
import tempfile
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "docs" / "images" / "sites"
MANIFEST = OUT / "marks.json"
VERSION = "0.1.14"
ARCHIVE_SHA256 = "8619e3fb03facda11a9c48db02ab5899704f2e9f8ca997a7e8a49ee1cfe9bce6"
# Set from the hash write() prints, so --check proves the tiles came from this script and archive.
MANIFEST_SHA256 = "53c105c48d8756f728cbb54e0a1fa32b435aad8703632f1c78507f254f289ac1"
TILE = 32
INSET = 5


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def site_marks():
    sys.path.insert(0, str(ROOT / "scripts"))
    from importlib import import_module
    return [file for _, _, file in import_module("site-actions-doc").SITES]


def tile(svg):
    """Nest a mark inside a rounded light tile. The mark keeps its own viewBox and drawing."""
    svg = re.sub(r"^\s*<\?xml[^>]*\?>\s*", "", svg)
    match = re.match(r"<svg\b([^>]*)>", svg)
    if not match or "viewBox" not in match.group(1):
        raise ValueError("mark has no <svg viewBox>")
    attrs = re.sub(r'\s(?:width|height|x|y)="[^"]*"', "", match.group(1))
    size = TILE - 2 * INSET
    inner = f'<svg x="{INSET}" y="{INSET}" width="{size}" height="{size}"{attrs}>' + svg[match.end():]
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{TILE}" height="{TILE}" viewBox="0 0 {TILE} {TILE}">'
            f'<rect x="0.5" y="0.5" width="{TILE - 1}" height="{TILE - 1}" rx="7" fill="#f4f4f2" stroke="#141414" stroke-opacity="0.14"/>'
            f"{inner.strip()}</svg>\n")


def write():
    name = f"vapor-ui-v{VERSION}.tar.gz"
    url = f"https://github.com/vaportown/vapor-ui/releases/download/v{VERSION}/{name}"
    with urllib.request.urlopen(url, timeout=60) as response:
        archive = response.read()
    digest = sha256(archive)
    if digest != ARCHIVE_SHA256:
        sys.exit(f"site-marks: {name} sha256 {digest} differs from the pin")
    prefix = f"vapor-ui-v{VERSION}/marks/"
    # Write into a scratch folder and replace the tiles only after every mark verifies.
    staged = pathlib.Path(tempfile.mkdtemp(prefix="site-marks-"))
    try:
        with tarfile.open(fileobj=io.BytesIO(archive), mode="r:gz") as tar:
            read = lambda path: tar.extractfile(prefix + path).read()
            index = json.loads(read("index.json"))
            licenses = read("LICENSES.txt")
            if sha256(licenses) != index["licenses"]:
                sys.exit("site-marks: LICENSES.txt differs from the release index")
            manifest = {"vapor-ui": VERSION, "archive": digest, "marks": {}}
            for mark in site_marks():
                entry = index["marks"].get(mark)
                if entry is None:
                    sys.exit(f"site-marks: Vapor UI {VERSION} has no mark {mark}")
                source = read(entry["file"])
                if sha256(source) != entry["sha256"]:
                    sys.exit(f"site-marks: {mark} differs from the release index")
                data = tile(source.decode("utf-8")).encode("utf-8")
                (staged / f"{mark}.svg").write_bytes(data)
                manifest["marks"][mark] = {"source": entry["sha256"], "tile": sha256(data)}
        (staged / "LICENSES.txt").write_bytes(licenses)
        manifest["licenses"] = sha256(licenses)
        text = json.dumps(manifest, indent=2) + "\n"
        (staged / "marks.json").write_text(text)
        for old in list(OUT.glob("*.svg")) + [OUT / "LICENSES.txt", MANIFEST]:
            old.unlink(missing_ok=True)
        for new in staged.iterdir():
            shutil.copyfile(new, OUT / new.name)
    finally:
        shutil.rmtree(staged, ignore_errors=True)
    print(f"marks.json {sha256(text.encode('utf-8'))}")
    print(f"archive {digest}")


def check():
    raw = MANIFEST.read_bytes()
    manifest = json.loads(raw)
    problems = []
    if sha256(raw) != MANIFEST_SHA256:
        problems.append("marks.json differs from MANIFEST_SHA256: run scripts/site-marks.py and update the pin")
    if manifest.get("vapor-ui") != VERSION:
        problems.append(f"marks.json is from Vapor UI {manifest.get('vapor-ui')}, not {VERSION}: run scripts/site-marks.py")
    if manifest.get("archive") != ARCHIVE_SHA256:
        problems.append("marks.json does not match the pinned archive")
    wanted = site_marks()
    if sorted(manifest["marks"]) != sorted(wanted):
        problems.append("marks.json and SITES list different marks: run scripts/site-marks.py")
    for mark, entry in manifest["marks"].items():
        path = OUT / f"{mark}.svg"
        if not path.exists() or sha256(path.read_bytes()) != entry["tile"]:
            problems.append(f"{mark}.svg differs from marks.json")
    if sha256((OUT / "LICENSES.txt").read_bytes()) != manifest.get("licenses"):
        problems.append("LICENSES.txt differs from marks.json")
    expected = {f"{m}.svg" for m in wanted} | {"LICENSES.txt", "marks.json"}
    problems += [f"{p.name}: not a site mark" for p in OUT.iterdir() if p.name not in expected]
    if problems:
        sys.exit("site-marks: " + "\n".join(problems))


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        check()
    elif len(sys.argv) == 1:
        write()
    else:
        sys.exit("usage: scripts/site-marks.py [--check]")
