# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Rehearse the paired Watch link and signatures only in the disposable lab.

No incoming app, signing identity or release path. The shipping check must
continue to reject each program independently, including after signing.
"""
import hashlib
import re
import subprocess


# Pin the complete set of filenames and contents at Apple 1a220bb134c0dbed9b9586e2f8f58ea4e5cd0841.
TAB_LINK = 'ff35a47c25449afc6941095048c2bf014e22af603fc491e433849a46b56adfd5'
# Private arm64 archive built from Vapor 0.7.70 (1471ef7e10981be6aab9d851f7313257c1b0d4fb), paired-watch only.
ARCHIVE = '6100a0a7d57c4b788bf70aeef5b80a3a7ec2903eaa82d09c399619c80e0e0054'
APP_LINKS = 'c3313574669915c2cd5a154dcf4a6bb4a36266b9529620d255f84a175e77c23f'
APP_ID = 'town.vapor.browser'
CODEC_ID = APP_ID + '.codec'
APP_RPATH = '@executable_path/../Frameworks'
SWIFT = '/usr/lib/swift'
WATCH = ['_vapor_watch_free', '_vapor_watch_new', '_vapor_watch_paired_new', '_vapor_watch_step']
CODEC_IMPORTS = sorted('_$s15VaporWatchCodec03TabB7Encoder' + suffix for suffix in ['CACycfC', 'CMa', 'CMn'])


def require(valid, message):
    if not valid:
        raise SystemExit(message)


def regular(path):
    require(not path.is_symlink() and path.is_file() and path.stat().st_nlink == 1,
            f'Expected one private copy of {path.name}')


def source_hash(folder, encoder):
    require(not folder.is_symlink() and folder.is_dir(), 'Linked TabLink source directory')
    digest = hashlib.sha256()
    for entry in sorted([*folder.iterdir(), encoder], key=lambda file: file.name):
        regular(entry)
        require(re.fullmatch(r'[A-Za-z0-9_]+\.swift', entry.name), 'Unexpected TabLink input')
        digest.update(f'{hashlib.sha256(entry.read_bytes()).hexdigest()}  {entry.name}\n'.encode('ascii'))
    return digest.hexdigest()


def check_inputs(connected, encoder, library):
    require(source_hash(connected / 'Vendor/VaporTabLink', encoder) == TAB_LINK, 'Review the full Apple TabLink revision')
    archive = library / 'libvapor_app_core.a'
    regular(archive)
    with archive.open('rb') as source:
        require(hashlib.file_digest(source, 'sha256').hexdigest() == ARCHIVE, 'Unreviewed paired Watch SDK')


def check_layout(contents, name):
    for directory, expected in [(contents, {'MacOS', 'Frameworks'}),
                                (contents / 'MacOS', {'vapor-browser'}), (contents / 'Frameworks', {name})]:
        require(not directory.is_symlink() and directory.is_dir() and
                {p.name for p in directory.iterdir()} == expected, 'Unexpected paired Watch product layout')
    for path in (contents / 'MacOS/vapor-browser', contents / 'Frameworks' / name):
        regular(path)


def paths(loads):
    result = re.findall(r'cmd LC_RPATH\s+cmdsize \d+\s+path (.+?) \(offset \d+\)', loads)
    require(len(result) == loads.count('cmd LC_RPATH') and len(result) == len(set(result)),
            'Duplicate or unrecognized library search path')
    return result


def check_signature(output, identifier, entitlements):
    expected = {'Identifier': identifier, 'TeamIdentifier': 'not set', 'Signature': 'adhoc'}
    for key, value in expected.items():
        require(re.findall(r'^' + key + r'=(.*)$', output, re.M) == [value], 'Unexpected lab signature')
    require(not entitlements and re.findall(r'^CodeDirectory .*? flags=(\S+)', output, re.M)
            == ['0x10002(adhoc,runtime)'], 'Expected hardened lab signature with no entitlements')


def check_symbols(imported, exported):
    require(not any('VTCompression' in symbol for symbol in imported + exported),
            'The app cannot call compression directly')
    require(sorted(symbol for symbol in imported if 'VaporWatchCodec' in symbol) == CODEC_IMPORTS,
            'Unexpected app codec imports')
    require(sorted(symbol for symbol in exported if symbol.startswith('_vapor_watch_')) == WATCH,
            'Unexpected transport exports')


def sign_and_verify(contents, name, run):
    check_layout(contents, name)
    app = contents / 'MacOS/vapor-browser'
    dylib = contents / 'Frameworks' / name
    # Use a single fixed Sparkle search directory. The codec has a direct
    # loader-relative dependency, independent of every search directory.
    original = paths(run('xcrun', 'otool', '-l', app))
    edits = [arg for path in original if path != SWIFT for arg in ('-delete_rpath', path)]
    run('xcrun', 'install_name_tool', *edits, '-add_rpath', APP_RPATH, app)
    for binary, identifier, expected in [(dylib, CODEC_ID, [SWIFT]), (app, APP_ID, [SWIFT, APP_RPATH])]:
        run('codesign', '--force', '--options', 'runtime', '--timestamp=none', '--identifier', identifier,
            '--sign', '-', binary)
        run('codesign', '--verify', '--strict', binary)
        signature = subprocess.run(['codesign', '--display', '--verbose=3', binary], stdin=subprocess.DEVNULL,
                                   capture_output=True, check=True, text=True, timeout=20)
        check_signature(signature.stderr, identifier, run('codesign', '-d', '--entitlements', '-', binary))
        require(paths(run('xcrun', 'otool', '-l', binary)) == expected, 'Unexpected final search path')
    check_layout(contents, name)
    check_symbols(run('xcrun', 'nm', '-ju', app).splitlines(), run('xcrun', 'nm', '-gjU', app).splitlines())
