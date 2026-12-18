#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Inspect a separately reviewed, signed Watch pair. Never sign, install, or run it."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import runpy
import signal
import stat
import subprocess

SCRIPTS = Path(__file__).resolve().parent
CODEC = runpy.run_path(str(SCRIPTS / 'check-private-watch-codec.py'))
PAIR = runpy.run_path(str(SCRIPTS / 'qualify-private-watch-pair.py'))
require = PAIR['require']
TEAM = '8AAP53VTW3'
TAB_SERVICE = '_vapor-tab._tcp'
WATCH_SERVICE = '_vapor-watch._tcp'
TAB_USAGE = 'Send encrypted screen updates from a shared tab to your paired iPhone on the local network.'
WATCH_USAGE = TAB_USAGE + ' Taps and scrolling on a shared tab require separate approval.'
APP = 'MacOS/vapor-browser'
LIBRARY = 'Frameworks/' + CODEC['NAME']
FRAMEWORK = 'Frameworks/Sparkle.framework/'
SPARKLE = FRAMEWORK + 'Versions/B/'
HELPERS = {'MacOS/' + name: name for name in ('vapor-phone-passkey', 'vapor-engram-worker')}
NESTED = {
    SPARKLE + 'Sparkle': 'org.sparkle-project.Sparkle',
    SPARKLE + 'Autoupdate': 'Autoupdate',
    SPARKLE + 'Updater.app/Contents/MacOS/Updater': 'org.sparkle-project.Sparkle.Updater',
    SPARKLE + 'XPCServices/Installer.xpc/Contents/MacOS/Installer': 'org.sparkle-project.InstallerLauncher',
    SPARKLE + 'XPCServices/Downloader.xpc/Contents/MacOS/Downloader': 'org.sparkle-project.DownloaderService',
}
PROGRAMS = {APP: PAIR['APP_ID'], LIBRARY: PAIR['CODEC_ID'], **HELPERS, **NESTED}
MAGIC = {bytes.fromhex(tag) for tag in ('feedface', 'cefaedfe', 'feedfacf', 'cffaedfe',
                                        'cafebabe', 'bebafeca', 'cafebabf', 'bfbafeca')}
LINKS = {FRAMEWORK + name: 'Versions/Current/' + name for name in (
    'Autoupdate', 'Headers', 'Modules', 'PrivateHeaders', 'Resources', 'Sparkle', 'Updater.app', 'XPCServices')}
LINKS[FRAMEWORK + 'Versions/Current'] = 'B'


def layout(bundle):
    return inventory(bundle, 'VaporBrowser.app', ticket=True, codec=True)


def inventory(bundle, name, *, ticket, codec):
    require(bundle.name == name and bundle.is_dir() and not bundle.is_symlink()
            and {p.name for p in bundle.iterdir()} == {'Contents'}, 'Expected a standalone VaporBrowser.app')
    contents = bundle / 'Contents'
    root = {'Info.plist', '_CodeSignature', 'Resources', 'MacOS', 'Frameworks'}
    if ticket:
        root.add('CodeResources')
    frameworks = {'Sparkle.framework'}
    if codec:
        frameworks.add(CODEC['NAME'])
    for folder, names in (
        (contents, root),
        (contents / 'MacOS', {Path(name).name for name in [APP, *HELPERS]}),
        (contents / 'Frameworks', frameworks),
    ):
        require(not folder.is_symlink() and folder.is_dir() and {p.name for p in folder.iterdir()} == names,
                'Unexpected staged package layout')
    links, programs = {}, set()
    for path in contents.rglob('*'):
        name = path.relative_to(contents).as_posix()
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode):
            links[name] = os.readlink(path)
        elif not stat.S_ISDIR(info.st_mode):
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, 'Expected a private copy of every staged file')
            if info.st_mode & 0o111:
                programs.add(name)
            else:
                with path.open('rb') as source:
                    require(source.read(4) not in MAGIC, 'Unexpected non-executable Mach-O file')
    require(links == LINKS and all((contents / name).exists() and
                                   (contents / name).resolve(strict=True).is_relative_to(contents.resolve())
                                   for name in links), 'Unexpected framework link')
    expected = set(PROGRAMS) if codec else set(PROGRAMS) - {LIBRARY}
    require(programs == expected, 'Unexpected, missing, or non-executable program')
    return contents


def digest(path, expected):
    require(re.fullmatch(r'[0-9a-f]{64}', expected), 'Use an independently reviewed SHA-256 digest')
    checksum = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            checksum.update(block)
    require(checksum.hexdigest() == expected, 'Signed binary differs from its review')


def release_identity(info, version, build):
    require(re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version) and re.fullmatch(r'[1-9][0-9]*', build),
            'Expected a release version and build number')
    expected = {
        'CFBundleIdentifier': PAIR['APP_ID'], 'CFBundleExecutable': 'vapor-browser',
        'CFBundleShortVersionString': version, 'CFBundleVersion': build, 'LSMinimumSystemVersion': '14.0',
        'SUPublicEDKey': 'xGTS/XMx40zx4cg4pYuaosFSzpG27wYBP2C+2ik7i44=',
        'SUFeedURL': 'https://github.com/vaportown/vapor-browser/releases/latest/download/appcast.xml',
    }
    require(info.get('VaporOfficialRelease') is True and all(info.get(k) == v for k, v in expected.items()),
            'Unexpected release identity, platform, or update settings')


def metadata(info, version, build):
    release_identity(info, version, build)
    require(info.get('NSBonjourServices') == [TAB_SERVICE, WATCH_SERVICE]
            and info.get('NSLocalNetworkUsageDescription') == WATCH_USAGE,
            'Expected only the shared tab and Watch services and reviewed usage explanation')


def signing_info(output, identifier, rights, ticket):
    for key, value in [('Identifier', identifier), ('TeamIdentifier', TEAM)]:
        require(re.findall('^' + key + '=(.*)$', output, re.M) == [value], 'Unexpected signing identity')
    require(re.findall(r'^CodeDirectory .*? flags=(\S+)', output, re.M) == ['0x10000(runtime)']
            and len(re.findall(r'^Timestamp=.+$', output, re.M)) == 1, 'Expected a timestamped hardened runtime')
    # Sparkle signs its downloader with an empty entitlement dictionary.
    require(not rights or (identifier == 'org.sparkle-project.DownloaderService' and rights.strip() == '[Dict]'),
            'Unexpected entitlements')
    if ticket:
        require(re.findall(r'^Notarization Ticket=(.*)$', output, re.M) == ['stapled'], 'Missing stapled ticket')


def signature(path, identifier, architectures, *, ticket=False):
    requirement = (f'anchor apple generic and identifier "{identifier}" and certificate leaf[subject.OU] = "{TEAM}"'
                   ' and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
                   ' and certificate 1[field.1.2.840.113635.100.6.2.6] exists'
                   ' and !(entitlement["com.apple.security.cs.disable-library-validation"] exists)'
                   ' and !(entitlement["com.apple.security.get-task-allow"] exists)')
    def codesign(*args):
        return subprocess.run(['/usr/bin/codesign', *args, path], stdin=subprocess.DEVNULL, capture_output=True,
                              text=True, check=True, timeout=35)
    codesign('--verify', '--strict', '--all-architectures', *(['--deep'] if ticket else []), '-R=' + requirement)
    for arch in architectures:
        output = codesign('-d', '--verbose=4', '--arch', arch).stderr
        rights = codesign('-d', '--entitlements', '-', '--arch', arch).stdout
        signing_info(output, identifier, rights, ticket)


def loader(loads, *, library):
    expected = [PAIR['SWIFT']] if library else [PAIR['SWIFT'], PAIR['APP_RPATH']]
    require(PAIR['paths'](loads) == expected and 'LC_DYLD_ENVIRONMENT' not in loads, 'Unexpected search paths')
    command = 'LC_ID_DYLIB' if library else 'LC_LOAD_DYLIB'
    pattern = r'cmd (LC_\w+)\s+cmdsize \d+\s+name ' + re.escape(CODEC['LOAD']) + r' \(offset \d+\)'
    require(re.findall(pattern, loads) == [command], 'Expected a direct loader-relative codec dependency')


def verify_program(contents, name, identifier):
    run = CODEC['run']
    program = contents / name
    arches = ['arm64', 'x86_64'] if name in NESTED else ['arm64']
    require(sorted(run('xcrun', 'lipo', '-archs', program).split()) == arches, 'Unexpected architecture')
    signature(program, identifier, arches)
    if name in HELPERS:
        require(not CODEC['FENCE']['binary_errors'](program), 'Unexpected helper capability')


def verify_linkage(app, codec, *, private):
    run = CODEC['run']
    CODEC['verify_codec'](codec)
    markers = {'VaporWatchCodec', *PAIR['WATCH']}
    if private:
        markers.update(message.decode() for message in CODEC['PRIVATE_POLICY'])
        CODEC['private_runtime'](app)
    CODEC['verify_binary'](app, markers)
    dependencies = CODEC['libraries'](app)
    CODEC['check_loader'](dependencies)
    CODEC['check_lines']('paired Browser libraries', dependencies, PAIR['APP_LINKS'])
    PAIR['check_symbols'](run('xcrun', 'nm', '-ju', app).splitlines(), run('xcrun', 'nm', '-gjU', app).splitlines())
    loader(run('xcrun', 'otool', '-l', app), library=False)
    loader(run('xcrun', 'otool', '-l', codec), library=True)


def pinned_contents(bundle, app_digest, codec_digest):
    contents = layout(bundle)
    digest(contents / APP, app_digest)
    digest(contents / LIBRARY, codec_digest)
    return contents


def verify_programs(bundle, contents, app_digest, codec_digest, *, private):
    signature(bundle, PAIR['APP_ID'], ['arm64'], ticket=True)
    for name, identifier in PROGRAMS.items():
        verify_program(contents, name, identifier)
    verify_linkage(contents / APP, contents / LIBRARY, private=private)
    pinned_contents(bundle, app_digest, codec_digest)


def verify(bundle, version, build, app_digest, codec_digest):
    contents = pinned_contents(bundle, app_digest, codec_digest)
    metadata(plistlib.loads((contents / 'Info.plist').read_bytes()), version, build)
    program = (contents / APP).read_bytes()
    require(not any(message in program for message in CODEC['PRIVATE_POLICY']), 'Unexpected private Watch build')
    verify_programs(bundle, contents, app_digest, codec_digest, private=False)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path)
    for name in ('version', 'build', 'app-digest', 'codec-digest'):
        parser.add_argument('--' + name, required=True)
    args = parser.parse_args()
    os.environ['PATH'] = '/usr/bin:/bin:/usr/sbin:/sbin'
    signal.alarm(240)
    verify(args.bundle.absolute(), args.version, args.build, args.app_digest, args.codec_digest)
    print('Staged Watch signatures and loading verified. Release and device checks remain separate.')
