#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Check the Mac and iPhone tab protocol sources without fetching app dependencies.

Run scripts/check-tab-link.py --sync <full-commit> with a trusted vapor-mac sibling
to import a reviewed revision. CI checks each file against its committed SHA-256.
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[1]
PIN = ROOT / "Vendor" / "VaporTabLink.json"
FILES = ROOT / "Vendor" / "VaporTabLink"
SOURCE = "Sources/VaporTabLink"


def digest(files):
    return {name: hashlib.sha256(blob).hexdigest() for name, blob in sorted(files.items())}


def read_upstream(repo, commit):
    def git(*args):
        return subprocess.check_output(["git", "-C", repo, *args])

    folder = f"{commit}:{SOURCE}"
    names = git("ls-tree", "-z", "--name-only", folder).decode().rstrip("\0").split("\0")
    if not all(re.fullmatch(r"[A-Za-z0-9_]+\.swift", name) for name in names):
        raise SystemExit("Expected only Swift sources in " + SOURCE)
    return {name: git("show", f"{folder}/{name}") for name in names}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=ROOT.parent / "vapor-mac")
    parser.add_argument("--sync", help="Import the Swift files at a reviewed revision")
    opts = parser.parse_args()
    pin = {} if opts.sync else json.loads(PIN.read_text(encoding="utf-8"))
    commit = opts.sync or pin["revision"]
    if not re.fullmatch("[a-f0-9]{40}", commit):
        raise SystemExit("Expected a full vapor-mac commit ID")
    trusted = opts.source / ".git"
    if opts.sync and not trusted.exists():
        raise SystemExit("Supply the trusted vapor-mac clone with --source")
    if FILES.parent.is_symlink() or FILES.is_symlink() or PIN.is_symlink():
        raise SystemExit("Expected the tab sources and manifest inside this checkout")
    upstream = read_upstream(opts.source, commit) if trusted.exists() else None
    if opts.sync:
        FILES.mkdir(parents=True, exist_ok=True)
        pin = {"revision": commit, "sha256": digest(upstream)}
        for name, blob in upstream.items():
            target = FILES / name
            if target.is_symlink():
                raise SystemExit("Refusing to overwrite a symbolic link")
            target.write_bytes(blob)
        PIN.write_text(json.dumps(pin, indent=2) + "\n", encoding="utf-8")

    if any(item.is_symlink() or not item.is_file() for item in FILES.iterdir()):
        raise SystemExit("Unexpected file in " + str(FILES))
    files = {item.name: item.read_bytes() for item in FILES.iterdir()}
    if not files or digest(files) != pin["sha256"] or upstream is not None and files != upstream:
        raise SystemExit("VaporTabLink differs from the pinned vapor-mac sources at " + commit)
    print(f"VaporTabLink: {len(files)} files match {commit}")


if __name__ == "__main__":
    main()
