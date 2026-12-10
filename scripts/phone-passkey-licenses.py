#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Collect licenses for the worker's transitive macOS build and runtime dependencies."""

import json
from pathlib import Path
import subprocess
import sys


def collect(manifest, target):
    cargo = ["--manifest-path", manifest, "--locked"]
    metadata = json.loads(subprocess.check_output(
        ["cargo", "metadata", *cargo, "--format-version", "1", "--filter-platform", target]
    ))
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    root = metadata["resolve"]["root"]
    pending = [root]
    included = set()
    while pending:
        crate = pending.pop()
        if crate in included:
            continue
        included.add(crate)
        for dependency in nodes[crate]["deps"]:
            if any(kind["kind"] != "dev" for kind in dependency["dep_kinds"]):
                pending.append(dependency["pkg"])

    included.remove(root)
    for package in sorted(metadata["packages"], key=lambda item: (item["name"], item["version"])):
        if package["id"] not in included:
            continue
        directory = Path(package["manifest_path"]).parent
        print(f"\n{package['name']} {package['version']} ({package['license'] or 'see license text'})")
        if package["source"] and package["source"].startswith("registry+"):
            name, version = package["name"], package["version"]
            print(f"Source: https://static.crates.io/crates/{name}/{name}-{version}.crate")
        elif package["repository"]:
            print(package["repository"])
        licenses = {
            file for file in directory.iterdir()
            if file.is_file() and file.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE"))
        }
        if package["license_file"]:
            licenses.add(directory / package["license_file"])
        if package["name"] == "openssl-src":
            licenses.add(directory / "openssl" / "LICENSE.txt")
        for file in sorted(licenses):
            print(f"\n{file.name}\n")
            print(file.read_text(encoding="utf-8"))


if __name__ == "__main__":
    collect(*sys.argv[1:])
