#!/usr/bin/env python3
"""Fail if remote view code can reach a release build or a caller.

The frame source, input injection, and encoder live in the VaporBrowserRemoteView target
until the view channel, the hold, and the presence check ship. This check holds two fences:

1. Package: no product and no non-test target depends on VaporBrowserRemoteView, and its
   sources compile only under VAPOR_REMOTE_VIEW_LAB, which Package.swift defines for debug
   builds alone. Every source file is wrapped in that condition.
2. Callers: no source outside the fenced target and its tests names the target, the flag,
   or a view command, so no route, /rpc command, MCP tool, CLI command, socket, or XPC
   service reaches it.

With --binary, it also reads a built executable and fails if any symbol or string of the
fenced target is in it.

Usage: check-remote-view-fence.py [--package-json FILE] [--binary PATH ...] [--root DIR]
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

TARGET = 'VaporBrowserRemoteView'
TESTS = 'VaporBrowserRemoteViewTests'
FLAG = 'VAPOR_REMOTE_VIEW_LAB'
# Names a caller would need to reach the fenced code: the module, the flag, its types,
# the page script's world and handler, and the view commands design 16 reserves.
CALLER_NAMES = re.compile(
    r'VaporBrowserRemoteView|VAPOR_REMOTE_VIEW_LAB|RemoteView[A-Z]\w*|SnapshotFrameSource|'
    r'town\.vapor\.view|townVaporView|"view\.(attach|input|control|detach|open|still|challenge|restart|close)"')
# APIs that resolve a real state folder: a persistent website store, defaults, or a folder
# in the home directory. The fenced code and its tests use non-persistent stores and the
# temporary folder only.
STATE_PATHS = re.compile(
    r'WKWebsiteDataStore\.default|\.default\(\)|forIdentifier:|applicationSupportDirectory|cachesDirectory|'
    r'libraryDirectory|homeDirectory|NSHomeDirectory|UserDefaults|Library/|\.config/|HTTPCookieStorage\.shared|URLCache\.shared')
BINARY_MARKERS = (b'VaporBrowserRemoteView', b'RemoteViewInjector', b'SnapshotFrameSource', b'RemoteViewEncoder',
                  b'town.vapor.view', b'townVaporView')


def package_errors(package):
    errors = []
    targets = {t['name']: t for t in package.get('targets', [])}
    if TARGET not in targets:
        return [f'{TARGET} target is missing']
    for name, target in targets.items():
        deps = {next(iter(d.values()))[0] for d in target.get('dependencies', [])}
        if TARGET in deps and target.get('type') != 'test':
            errors.append(f'{name} ({target.get("type")}) depends on {TARGET}; only test targets may')
    for product in package.get('products', []):
        if TARGET in product.get('targets', []):
            errors.append(f'product {product.get("name")} includes {TARGET}')
    defines = [s for s in targets[TARGET].get('settings', [])
               if s.get('tool') == 'swift' and s.get('kind', {}).get('define', {}).get('_0') == FLAG]
    if len(defines) != 1 or (defines[0].get('condition') or {}).get('config') != 'debug':
        errors.append(f'{TARGET} must define {FLAG} for the debug configuration only')
    return errors


def source_errors(root):
    errors = []
    fenced = root / 'Sources' / TARGET
    sources = sorted(fenced.glob('**/*.swift'))
    if not sources:
        errors.append(f'no sources under {fenced.relative_to(root)}')
    for path in sources:
        lines = [line.strip() for line in path.read_text(encoding='utf-8').splitlines()]
        code = [line for line in lines if line and not line.startswith('//')]
        if not code or code[0] != f'#if {FLAG}' or code[-1] != '#endif':
            errors.append(f'{path.relative_to(root)}: not wrapped in #if {FLAG} ... #endif')
    for path in sources + sorted((root / 'Tests' / TESTS).glob('**/*.swift')):
        for number, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
            if STATE_PATHS.search(line):
                errors.append(f'{path.relative_to(root)}:{number}: resolves a real state folder')
    for path in sorted(root.glob('Sources/**/*')):
        if not path.is_file() or path.is_relative_to(fenced) or path.suffix not in ('.swift', '.c', '.h', '.m', '.js', '.json', '.plist'):
            continue
        for number, line in enumerate(path.read_text(encoding='utf-8', errors='replace').splitlines(), 1):
            if CALLER_NAMES.search(line):
                errors.append(f'{path.relative_to(root)}:{number}: names fenced remote view code')
    for name in ('skills', 'mcpb'):
        for path in sorted((root / name).glob('**/*')):
            if path.is_file() and CALLER_NAMES.search(path.read_text(encoding='utf-8', errors='replace')):
                errors.append(f'{path.relative_to(root)}: names fenced remote view code')
    return errors


def binary_errors(path):
    data = Path(path).read_bytes()
    errors = [f'{path}: contains {marker.decode()}' for marker in BINARY_MARKERS if marker in data]
    try:
        symbols = subprocess.run(['nm', '-a', str(path)], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as error:
        return errors + [f'{path}: nm failed: {error}']
    if TARGET in symbols or 'RemoteView' in symbols:
        errors.append(f'{path}: has {TARGET} symbols')
    return errors


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', default=Path(__file__).resolve().parent.parent, type=Path)
    parser.add_argument('--package-json', type=Path)
    parser.add_argument('--binary', action='append', default=[])
    args = parser.parse_args(argv)
    root = args.root.resolve()
    if args.package_json:
        package = json.loads(args.package_json.read_text())
    else:
        package = json.loads(subprocess.run(['swift', 'package', '--package-path', str(root), 'dump-package'],
                                            capture_output=True, text=True, check=True).stdout)
    errors = package_errors(package) + source_errors(root)
    for binary in args.binary:
        errors += binary_errors(binary)
    for error in errors:
        print(f'remote view fence: {error}', file=sys.stderr)
    if not errors:
        print(f'remote view fence holds ({len(args.binary)} binaries checked).')
    return 1 if errors else 0


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
