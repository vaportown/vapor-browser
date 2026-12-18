#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Fail if remote view code can reach a release build or a caller.

The frame source, input injection, and encoder live in the VaporBrowserRemoteView target
until the view channel, the hold, and the presence check ship. This check holds two fences:

1. Package: no product and no non-test target depends on VaporBrowserRemoteView, and its
   sources compile only under VAPOR_REMOTE_VIEW_LAB, which Package.swift defines for debug
   builds alone. Every source file is wrapped in that condition.
   A fenced file holds one block: no `#else` or `#elseif` at its top level, and no code
   after the block closes.
2. Callers: no source outside the fenced target and its tests names the target, the flag,
   or a view command, so no route, /rpc command, MCP tool, CLI command, socket, or XPC
   service reaches it.
3. Capabilities: no source outside the fenced target and its tests uses what the fenced
   code does (synthesized events sent to a view's responders, the text input client, the
   tracking-area owner, a key-window override, VideoToolbox compression, WebKit's private
   switch by selector or key-value coding, selectors built at run time), so a copy under
   new names fails too. Nothing anywhere, the fenced code included, may post to or watch
   the system's event stream or drive other apps.

With --binary, it also reads a built executable and fails if any symbol or string of the
fenced target, or any selector or function of those capabilities, is in it.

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
# the page script's world and handler, and the reserved view commands.
CALLER_NAMES = re.compile(
    r'VaporBrowserRemoteView|VAPOR_REMOTE_VIEW_LAB|RemoteView[A-Z]\w*|SnapshotFrameSource|'
    r'town\.vapor\.view|townVaporView|"view\.(attach|input|control|detach|open|still|challenge|restart|close)"')
# APIs that resolve a real state folder: a persistent website store, defaults, or a folder
# in the home directory. The fenced code and its tests use non-persistent stores and the
# temporary folder only.
STATE_PATHS = re.compile(
    r'WKWebsiteDataStore\.default|\.default\(\)|forIdentifier:|applicationSupportDirectory|cachesDirectory|'
    r'libraryDirectory|homeDirectory|NSHomeDirectory|UserDefaults|Library/|\.config/|HTTPCookieStorage\.shared|URLCache\.shared')
# What the fenced code does, as product source would spell it. Product code uses none of these.
CAPABILITIES = re.compile(
    r'NSEvent\.(mouseEvent|keyEvent|enterExitEvent)\(|mouseEventWithType|keyEventWithType|enterExitEventWithType|'
    r'CGEvent\(scrollWheelEvent|insertText\(|insertText:|setMarkedText|unmarkText|trackingAreas|'
    r'override\s+(public\s+)?var\s+isKeyWindow|didBecomeKeyNotification|didResignKeyNotification|'
    r'VTCompressionSession|windowOcclusionDetectionEnabled|WindowOcclusionDetectionEnabled|'
    r'_webProcessIdentifier|_gpuProcessIdentifier|object_setClass|'
    r'CGEvent\(\s*(keyboardEventSource|mouseEventSource)|CGEventCreate(Keyboard|Mouse|ScrollWheel)Event|'
    # Selectors built at run time, which a name check cannot read, and key-value coding.
    r'NSSelectorFromString|sel_registerName|Selector\(\(|NSClassFromString|'
    r'(setValue|value)\([^)]*forKey:|(setValue|value)\(forKey:')
# Posting to the system's event stream, monitoring it, or driving other apps: refused
# everywhere, the fenced code and its tests included.
GLOBAL_EVENTS = re.compile(
    r'CGEventPost|\.post\(\s*tap:|postToPid|CGEventTapCreate|tapCreate\(|addGlobalMonitorForEvents|'
    r'AXUIElement|AXIsProcessTrusted|NSAppleScript|IOHIDPostEvent')
PRODUCT_SUFFIXES = ('.swift', '.c', '.h', '.m', '.mm', '.cpp', '.js', '.json', '.plist')
# A separate encoder library leaves VideoToolbox symbols out of its caller.
# Reject its load command and the private channel independently, even if the
# library has not been copied into the bundle or Swift symbols were stripped.
PRIVATE_WATCH_MARKERS = (b'VaporWatchCodec', b'VaporWatchTransport', b'VaporWatchPairedTransport',
                         b'_vapor_watch_new', b'_vapor_watch_step', b'_vapor_watch_free', b'_vapor_watch_paired_new')
# A command-line Swift flag can change startup even without the codec modules.
PRIVATE_POLICY = (b'Private Watch builds do not check for updates.',
                  b'Private Watch builds cannot manage the installed service or telemetry.')
BINARY_MARKERS = (b'VaporBrowserRemoteView', b'RemoteViewInjector', b'SnapshotFrameSource', b'RemoteViewEncoder',
                  b'RemoteViewApplication', b'town.vapor.view', b'townVaporView',
                  # Selectors and functions of the capabilities above.
                  b'_setWindowOcclusionDetectionEnabled:', b'_windowOcclusionDetectionEnabled', b'_webProcessIdentifier',
                  b'_gpuProcessIdentifier', b'insertText:replacementRange:', b'setMarkedText:selectedRange:replacementRange:',
                  b'unmarkText', b'mouseEventWithType:', b'keyEventWithType:', b'enterExitEventWithType:',
                  b'VTCompressionSessionCreate', b'VTCompressionSessionEncodeFrame',
                  # Key-value coding of the private switch resolves either spelling.
                  b'windowOcclusionDetectionEnabled', b'WindowOcclusionDetectionEnabled',
                  b'CGEventPost', b'CGEventTapCreate', b'addGlobalMonitorForEventsMatchingMask', b'AXUIElementPostKeyboardEvent') + PRIVATE_WATCH_MARKERS + PRIVATE_POLICY


def package_errors(package):
    errors = []
    targets = {t['name']: t for t in package.get('targets', [])}
    if TARGET not in targets:
        return [f'{TARGET} target is missing']
    for name, target in targets.items():
        if name in ('VaporWatchCodec', 'VaporWatchTransport', 'VaporWatchPairedTransport'):
            errors.append(f'{name} is private to the separate Watch checks')
        if target.get('type') != 'test':
            settings = json.dumps(target.get('settings', []))
            for flag in ('VAPOR_BROWSER_PRIVATE_WATCH', 'VAPOR_PRIVATE_TAB_CONTROL', 'VAPOR_PRIVATE_PAIRED_WATCH'):
                if flag in settings:
                    errors.append(f'{name} enables {flag} outside a test')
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


def wrapper_error(text):
    """None when the file is one `#if FLAG` block with nothing outside it and no top-level `#else`."""
    code = [line.strip() for line in text.splitlines()]
    code = [line for line in code if line and not line.startswith('//')]
    if not code or code[0] != f'#if {FLAG}' or code[-1] != '#endif':
        return f'not wrapped in #if {FLAG} ... #endif'
    depth = 0
    for index, line in enumerate(code):
        if line.startswith('#if'):
            depth += 1
        elif line.startswith('#endif'):
            depth -= 1
            if depth == 0 and index != len(code) - 1:
                return f'code outside the #if {FLAG} block'
        elif depth == 1 and (line.startswith('#else') or line.startswith('#elseif')):
            return f'#else or #elseif in the #if {FLAG} block compiles without the flag'
    return None


def source_errors(root):
    errors = []
    fenced = root / 'Sources' / TARGET
    sources = sorted(fenced.glob('**/*.swift'))
    if not sources:
        errors.append(f'no sources under {fenced.relative_to(root)}')
    tests = sorted((root / 'Tests' / TESTS).glob('**/*.swift'))
    for path in sources + tests:
        error = wrapper_error(path.read_text(encoding='utf-8'))
        if error:
            errors.append(f'{path.relative_to(root)}: {error}')
    for path in sources + tests:
        for number, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
            if STATE_PATHS.search(line):
                errors.append(f'{path.relative_to(root)}:{number}: resolves a real state folder')
            if GLOBAL_EVENTS.search(line):
                errors.append(f'{path.relative_to(root)}:{number}: posts or watches system events')
    product = [path for path in sorted(root.glob('Sources/**/*')) + sorted(root.glob('Resources/**/*'))
               if path.is_file() and not path.is_relative_to(fenced) and path.suffix in PRODUCT_SUFFIXES]
    for path in product:
        for number, line in enumerate(path.read_text(encoding='utf-8', errors='replace').splitlines(), 1):
            if CALLER_NAMES.search(line):
                errors.append(f'{path.relative_to(root)}:{number}: names fenced remote view code')
            if CAPABILITIES.search(line):
                errors.append(f'{path.relative_to(root)}:{number}: uses a remote view capability outside the fenced target')
            if GLOBAL_EVENTS.search(line):
                errors.append(f'{path.relative_to(root)}:{number}: posts or watches system events')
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
