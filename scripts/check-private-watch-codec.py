#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Build a disposable Browser and bind its dedicated codec to the same loopback tests.

Only the private Watch scripts call this. It never installs or launches the application.
The distribution check must refuse the executable and the library independently.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import signal
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
FENCE = runpy.run_path(str(ROOT / 'scripts/check-remote-view-fence.py'))
NAME = 'libVaporWatchCodec.dylib'
LOAD = '@loader_path/../Frameworks/' + NAME
# Reviewed Swift 6.4.4, Xcode 27C47, arm64 macOS 14.0. Recheck complete
# symbol lists when upgrading the compiler. Never learn pins from a build.
SOURCES = {
    'TabWatchEncoder.swift': '6a28d86c04e5a4e7f1ac58ae976cc331e478496179d090ce9513c6e13e1461ff',
    'TabVideoAccessUnit.swift': 'db7b350d3268145769d5410a39a45244661721352e11547515d292c2e0a12455',
    'TabLinkError.swift': 'e70282b612ef38853e21494241693193908705b6e7181ae919d479e6b7a982e9',
}
HEADER = 'b0008f947fe65e01bf66a58700dd73cb319dae8c6d9b195e68703eb7db67e9e6'
PAIRED_HEADER = 'cfb4c3a227aaafa1be8a8653f7d9140aee8dcd19ee27fa7c7ca52533fae07db4'
IMPORTS = '71f290924356a571c9d39e093e5a8813d59f5d53af896ab056752e39ffea6073'
EXPORTS = 'e5085bf52114269769186fdbf0a6a8b9280372f2dc6e2341d093ff17ab40a9e7'
LINKS = '81047ecfba376d4005b297c8f7bc3fdd6ad7e01c81b114813899b2d13e7b91d9'


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def run(*args, cwd=ROOT, timeout=55):
    result = subprocess.run(args, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            text=True, timeout=timeout)
    if result.returncode:
        print(result.stdout[-4000:], file=sys.stderr)
        result.check_returncode()
    return result.stdout


def build_browser(*args, cwd):
    jobs = os.environ.get('VAPOR_WATCH_CODEC_JOBS', '2')
    require(jobs in ('1', '2'), 'Choose 1 or 2 SwiftPM workers for the private Browser build.')
    print(f'Private Browser build with {jobs} SwiftPM workers, load averages {os.getloadavg()}', flush=True)
    # Stopping swift-build alone leaves its compiler and linker using the scratch tree.
    process = subprocess.Popen([*args, '-j', jobs], cwd=cwd, stdin=subprocess.DEVNULL, start_new_session=True)
    try:
        code = process.wait(timeout=600)
    except BaseException as error:
        if process.returncode is None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait(timeout=5)
        if isinstance(error, subprocess.TimeoutExpired):
            raise SystemExit(f'Private Browser build timed out after 600 seconds, load averages {os.getloadavg()}') from None
        raise
    if code:
        raise subprocess.CalledProcessError(code, process.args)


def check_digest(name, data, pin):
    require(hashlib.sha256(data).hexdigest() == pin, f'Unexpected {name}. Review the full input before updating its pin.')


def check_lines(name, values, pin):
    check_digest(name, ''.join(line + '\n' for line in sorted(values)).encode(), pin)


def libraries(path):
    lines = run('xcrun', 'otool', '-L', path).splitlines()
    return [line.strip().split(' (compatibility version')[0] for line in lines[1:]]


def check_loader(dependencies):
    bundled = []
    for path in dependencies:
        if path.startswith(('/System/Library/Frameworks/', '/usr/lib/')) and '..' not in Path(path).parts:
            continue
        bundled.append(path)
    require(sorted(bundled) == sorted([LOAD, '@rpath/Sparkle.framework/Versions/B/Sparkle']),
            'The private executable must load only Sparkle and its adjacent codec')


def verify_binary(path, markers):
    require(not path.is_symlink() and path.is_file(), f'Expected a regular binary at {path}')
    require(run('xcrun', 'lipo', '-archs', path).strip() == 'arm64', 'Unexpected architecture')
    info = run('xcrun', 'otool', '-l', path)
    require(re.findall(r'cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (\S+)\s+minos (\S+)', info)
            == [('1', '14.0')], 'Expected a macOS 14.0 deployment target')
    run('codesign', '--verify', '--strict', path)
    reasons = FENCE['binary_errors'](path)
    require(set(reasons) == {f'{path}: contains {marker}' for marker in markers},
            f'Unexpected distribution check result for {path.name} {reasons}')


PRIVATE_POLICY = FENCE['PRIVATE_POLICY']


def private_runtime(path):
    # The framework stays pinned and signed. Its updater must be absent
    # from the caller, including automatic, informational and relaunch paths.
    program = path.read_bytes()
    require(all(message in program for message in PRIVATE_POLICY), 'Missing private Watch policy')
    for marker in (b'SPUStandardUpdaterController', b'checkForUpdateInformation', b'startUpdater',
                   b'PendingDesktopRelaunchVersion', b'appcast.xml', b'VaporOfficialRelease', b'/bin/launchctl'):
        require(marker not in program, 'Unexpected updater, service manager or telemetry in private Watch')


def stage(work, apple):
    # The imported codec has no access to the app module, transport, profile or keys.
    # Swift's error declaration is the only shared definition it needs besides the parser.
    codec = work / 'codec'
    codec.mkdir()
    source = apple / 'Sources/VaporTabLink'
    require(not source.is_symlink(), 'Refusing a linked Apple source directory')
    for name, pin in SOURCES.items():
        file = source / ('TabLink.swift' if name == 'TabLinkError.swift' else name)
        require(not file.is_symlink(), f'Linked source {name}')
        data = file.read_bytes()
        if name == 'TabLinkError.swift':
            match = re.search(rb'^public (enum TabLinkError: Error, Sendable \{\n[^}]*\}\n)', data, re.M)
            require(match, 'Missing tab error declaration')
            data = match[1]
        check_digest(name, data, pin)
        (codec / name).write_bytes(data)
    check_digest('watch header', (work / 'vapor_watch.h').read_bytes(), HEADER)
    require((work / 'module.modulemap').read_bytes() ==
            b'module VaporWatchTransport { header "vapor_watch.h" export * }\n', 'Unexpected module definition')
    headers = work / 'headers'
    headers.mkdir()
    for name in ('module.modulemap', 'vapor_watch.h'):
        shutil.copyfile(work / name, headers / name)
    connected = work / 'connected'
    connected.mkdir()
    for name in ('Package.swift', 'Package.resolved'):
        shutil.copyfile(ROOT / name, connected / name)
    for name in ('Sources', 'Tests', 'Resources'):
        shutil.copytree(ROOT / name, connected / name)
    tab = connected / 'Vendor/VaporTabLink'
    tab.mkdir(parents=True)
    for file in source.iterdir():
        require(file.is_file() and not file.is_symlink() and re.fullmatch(r'[A-Za-z0-9_]+\.swift', file.name),
                f'Unknown TabLink input {file.name}')
        if file.name != 'TabWatchEncoder.swift':
            shutil.copyfile(file, tab / file.name)
    return connected, codec, headers


def paired_headers(work):
    # The app can use these declarations. The separately compiled codec cannot.
    src = work / 'paired'
    header, module = src / 'vapor_watch_paired.h', src / 'module.modulemap'
    require(not any(p.is_symlink() for p in (src, header, module)), 'Linked paired transport input')
    contents = header.read_bytes()
    check_digest('paired Watch header', contents, PAIRED_HEADER)
    definition = module.read_bytes()
    require(definition == b'module VaporWatchPairedTransport { header "vapor_watch_paired.h" export * }\n',
            'Unexpected paired transport module definition')
    copied = work / 'paired-headers'
    copied.mkdir()
    (copied / header.name).write_bytes(contents)
    (copied / module.name).write_bytes(definition)
    return copied


def verify_codec(dylib):
    verify_binary(dylib, {'VaporWatchCodec', 'VTCompressionSessionCreate', 'VTCompressionSessionEncodeFrame'})
    check_lines('codec imports', run('xcrun', 'nm', '-ju', dylib).splitlines(), IMPORTS)
    check_lines('codec exports', run('xcrun', 'nm', '-gjU', dylib).splitlines(), EXPORTS)
    check_lines('codec libraries', libraries(dylib), LINKS)


def build(work, apple, library, actions, paired, qualify=False):
    connected, codec, headers = stage(work, apple)
    if qualify:
        require(actions and paired and library == work, 'Use the private paired action runner for qualification')
        pair = runpy.run_path(str(ROOT / 'scripts/qualify-private-watch-pair.py'))
        pair['check_inputs'](connected, codec / 'TabWatchEncoder.swift', library)
    manifest = json.loads(run('xcrun', 'swift', 'package', 'dump-package', cwd=connected))
    errors = FENCE['package_errors'](manifest) + FENCE['source_errors'](connected)
    require(not errors, f'Private inputs failed the distribution source check {errors}')
    contents = work / 'Contents'
    frameworks = contents / 'Frameworks'
    frameworks.mkdir(parents=True)
    dylib = frameworks / NAME
    run('xcrun', 'swiftc', '-j1', '-swift-version', '6', '-warnings-as-errors', '-O',
        '-whole-module-optimization', '-package-name', 'connected', '-target', 'arm64-apple-macosx14.0',
        '-parse-as-library', '-I', headers, '-module-name', 'VaporWatchCodec', '-emit-library', '-emit-module',
        '-emit-module-path', codec / 'VaporWatchCodec.swiftmodule', '-Xlinker', '-install_name',
        '-Xlinker', LOAD, '-Xlinker', '-dead_strip', *sorted(codec.glob('*.swift')), '-o', dylib, timeout=90)
    verify_codec(dylib)
    print('Checked codec sources, imports, exports and linked libraries.', flush=True)

    common = ['xcrun', 'swift', 'build', '--disable-automatic-resolution', '--configuration', 'release',
              '--scratch-path', work / 'products']
    flags = ['-Xswiftc', '-DVAPOR_PRIVATE_TAB_CONTROL'] if actions else []
    markers = {'VaporWatchCodec', '_vapor_watch_new', '_vapor_watch_step', '_vapor_watch_free'}
    markers.update(message.decode() for message in PRIVATE_POLICY)
    if paired:
        flags.extend(['-Xswiftc', '-DVAPOR_PRIVATE_PAIRED_WATCH', '-Xswiftc', '-I', '-Xswiftc', paired_headers(work)])
        markers.add('_vapor_watch_paired_new')
    build_browser(*common, '--product', 'vapor-browser', '-Xswiftc', '-warnings-as-errors',
                  '-Xswiftc', '-I', '-Xswiftc', headers, '-Xswiftc', '-I', '-Xswiftc', codec,
                  '-Xswiftc', '-DVAPOR_BROWSER_PRIVATE_WATCH', *flags, '-Xlinker', f'-L{library}',
                  '-Xlinker', '-lvapor_app_core', '-Xlinker', f'-L{frameworks}', '-Xlinker', '-lVaporWatchCodec',
                  '-Xlinker', '-lbsm', '-Xlinker', '-framework', '-Xlinker', 'SystemConfiguration',
                  cwd=connected)
    product = Path(run(*common, '--show-bin-path', cwd=connected).strip()) / 'vapor-browser'
    executable = contents / 'MacOS/vapor-browser'
    executable.parent.mkdir()
    shutil.copy2(product, executable)
    check_loader(libraries(executable))
    verify_binary(executable, markers)
    private_runtime(executable)
    if qualify:
        pair['sign_and_verify'](contents, NAME, run)
        verify_codec(dylib)
        verify_binary(executable, markers)
        check_loader(libraries(executable))
        check_lines('paired Browser libraries', libraries(executable), pair['APP_LINKS'])
        print('Hardened ad-hoc signatures verified. Developer ID and notarization still required.', flush=True)
        if archive := os.environ.get('VAPOR_WATCH_REHEARSE_ARCHIVE'):
            rehearsal = runpy.run_path(str(ROOT / 'scripts/rehearse-private-watch.py'))
            rehearsal['rehearse'](Path(archive), contents, run)
    # Reuse the same bytes from the executable test in the synthetic host.
    test_codec = work / 'WatchDocumentTests.xctest/Contents/Frameworks' / NAME
    test_codec.parent.mkdir()
    shutil.copy2(dylib, test_codec)
    require(test_codec.read_bytes() == dylib.read_bytes(), 'Test codec changed during staging')
    print('The shipping check refused both private binaries for exactly the expected capabilities.')


if __name__ == '__main__':
    def interrupted(number, _frame):
        raise SystemExit(128 + number)

    for interrupted_by in (signal.SIGALRM, signal.SIGTERM, signal.SIGHUP):
        signal.signal(interrupted_by, interrupted)
    require(len(sys.argv) >= 5 and sys.argv[4] in ('0', '1') and
            sys.argv[5:] in ([], ['--paired'], ['--paired', '--qualify']),
            'Run through a private Watch script')
    build(*(Path(path).resolve() for path in sys.argv[1:4]), sys.argv[4] == '1', len(sys.argv) >= 6, len(sys.argv) == 7)
