# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Exercise the complete Browser layout with an ad hoc private executable.

Accept only an independently pinned public ZIP. Copy its signed helpers, Sparkle
and resources without changing them. Nothing is installed, launched or retained.
"""
import hashlib
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile


AUDIT = runpy.run_path(str(Path(__file__).with_name('check-staged-watch.py')))
PAIR = AUDIT['PAIR']
require = PAIR['require']
APP = AUDIT['APP']
LIBRARY = AUDIT['LIBRARY']
FRAMEWORK = AUDIT['FRAMEWORK']
NESTED = {**AUDIT['HELPERS'], **AUDIT['NESTED']}
LAB = 'BrowserWatchLab.app'
ID = 'town.vapor.browser.watch-lab'
VERSION = '0.13.5'
BUILD = '65'
ARCHIVE = '6db4f2362c83cd9891467a0e811b027c0f9e5eb93a7a46b22b244695fffe080e'
ZIP_SIZE = 9140730


def checksum(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def public_metadata(info):
    AUDIT['release_identity'](info, VERSION, BUILD)
    require(info.get('NSBonjourServices') == [AUDIT['TAB_SERVICE']]
            and info.get('NSLocalNetworkUsageDescription') == AUDIT['TAB_USAGE'],
            'Unexpected local discovery in the public input')


def private_info(info):
    public_metadata(info)
    result = {k: v for k, v in info.items() if not k.startswith('SU') and k != 'CFBundleURLTypes'}
    result.update(VaporOfficialRelease=False, CFBundleIdentifier=ID, CFBundleName='BrowserWatchLab',
                  CFBundleDisplayName='Private Browser Watch Lab', LSUIElement=True,
                  SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False,
                  NSBonjourServices=[AUDIT['TAB_SERVICE'], AUDIT['WATCH_SERVICE']],
                  NSLocalNetworkUsageDescription=AUDIT['WATCH_USAGE'])
    return result


def public_contents(archive, work, run):
    PAIR['regular'](archive)
    require(archive.stat().st_size == ZIP_SIZE, 'Unexpected public archive length')
    private = work / 'public.zip'
    shutil.copyfile(archive, private)
    AUDIT['digest'](private, ARCHIVE)
    extracted = work / 'source'
    run('/usr/bin/ditto', '-x', '-k', private, extracted)
    require({p.name for p in extracted.iterdir()} == {'VaporBrowser.app'}, 'Unexpected public archive layout')
    original = extracted / 'VaporBrowser.app'
    source = AUDIT['inventory'](original, 'VaporBrowser.app', ticket=True, codec=False)
    AUDIT['signature'](original, PAIR['APP_ID'], ['arm64'], ticket=True)
    public_metadata(plistlib.loads((source / 'Info.plist').read_bytes()))
    require(not AUDIT['CODEC']['FENCE']['binary_errors'](source / APP), 'Unexpected public Browser capability')
    return source


def ad_hoc(path, identifier, run):
    output = subprocess.run(['/usr/bin/codesign', '-d', '--verbose=4', path], check=True,
                            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
    PAIR['check_signature'](output.stderr, identifier, run('/usr/bin/codesign', '-d', '--entitlements', '-', path))


def rehearse(archive, pair, run):
    PAIR['check_layout'](pair, Path(LIBRARY).name)
    AUDIT['verify_linkage'](pair / APP, pair / LIBRARY, private=True)
    ad_hoc(pair / APP, PAIR['APP_ID'], run)
    ad_hoc(pair / LIBRARY, PAIR['CODEC_ID'], run)
    with tempfile.TemporaryDirectory(dir=pair.parent, prefix='package-') as temporary:
        work = Path(temporary)
        source = public_contents(archive, work, run)
        bundle = work / LAB
        contents = bundle / 'Contents'
        contents.mkdir(parents=True)
        for folder in ('MacOS', 'Frameworks'):
            (contents / folder).mkdir()
        for item in (FRAMEWORK, 'Resources'):
            shutil.copytree(source / item, contents / item, symlinks=True)
        for item in AUDIT['HELPERS']:
            shutil.copy2(source / item, contents / item)
        for item in (APP, LIBRARY):
            shutil.copy2(pair / item, contents / item)
        info = private_info(plistlib.loads((source / 'Info.plist').read_bytes()))
        (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
        run('/usr/bin/codesign', '--force', '--options', 'runtime', '--timestamp=none', '--sign', '-', bundle)
        run('/usr/bin/codesign', '--verify', '--deep', '--strict', '--all-architectures', bundle)
        AUDIT['inventory'](bundle, LAB, ticket=False, codec=True)
        require(plistlib.loads((contents / 'Info.plist').read_bytes()) == info, 'Lab metadata changed')
        ad_hoc(bundle, ID, run)
        ad_hoc(contents / APP, ID, run)
        ad_hoc(contents / LIBRARY, PAIR['CODEC_ID'], run)
        AUDIT['verify_linkage'](contents / APP, contents / LIBRARY, private=True)
        require(checksum(pair / LIBRARY) == checksum(contents / LIBRARY), 'Lab codec changed')
        for name, identifier in NESTED.items():
            require(checksum(source / name) == checksum(contents / name), 'Nested program changed')
            AUDIT['verify_program'](contents, name, identifier)
        try:
            AUDIT['verify'](bundle, VERSION, BUILD, checksum(contents / APP), checksum(contents / LIBRARY))
        except SystemExit as exc:
            require(str(exc) == 'Expected a standalone VaporBrowser.app', 'Unexpected staging error')
        else:
            raise SystemExit('Private app passed the release verifier')
    print('Verified the disposable complete layout. Distribution and staged admission both refused it.', flush=True)
