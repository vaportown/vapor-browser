#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Inspect an independently reviewed private Watch bundle without running or modifying it."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import runpy
import signal


AUDIT = runpy.run_path(str(Path(__file__).with_name('check-staged-watch.py')))
require = AUDIT['require']


def expected_metadata(version, build):
    require(re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version) and re.fullmatch(r'[1-9][0-9]*', build),
            'Expected the reviewed version and build number')
    # The peer checks the signed Browser identifier. Use a distinct display
    # name and a dedicated test Mac without another copy or a service.
    return {
        'CFBundleIdentifier': AUDIT['PAIR']['APP_ID'], 'CFBundleExecutable': 'vapor-browser',
        'CFBundleShortVersionString': version, 'CFBundleVersion': build, 'LSMinimumSystemVersion': '14.0',
        'CFBundleName': 'Vapor Browser', 'CFBundleDisplayName': 'Private Browser Watch',
        'CFBundlePackageType': 'APPL', 'CFBundleIconFile': 'AppIcon',
        'LSUIElement': True, 'NSHighResolutionCapable': True,
        'NSHumanReadableCopyright': 'Copyright © 2026 XTE Industries LLC. All rights reserved.',
        'NSAppTransportSecurity': {'NSAllowsArbitraryLoadsInWebContent': True},
        'NSBonjourServices': [AUDIT['TAB_SERVICE'], AUDIT['WATCH_SERVICE']],
        'NSLocalNetworkUsageDescription': AUDIT['WATCH_USAGE'],
        'SUEnableAutomaticChecks': False, 'SUAutomaticallyUpdate': False,
        'VaporOfficialRelease': False,
    }


def verify(bundle, version, build, app_digest, codec_digest):
    contents = AUDIT['pinned_contents'](bundle, app_digest, codec_digest)
    # Require exact bytes, including types and all keys. No URL handlers,
    # update feeds, launch overrides or extra local services.
    expected = plistlib.dumps(expected_metadata(version, build), sort_keys=True)
    metadata = contents / 'Info.plist'
    with metadata.open('rb') as source:
        require(source.read(len(expected) + 1) == expected, 'Unexpected private Watch metadata')
    AUDIT['verify_programs'](bundle, contents, app_digest, codec_digest, private=True)
    with metadata.open('rb') as source:
        require(source.read(len(expected) + 1) == expected, 'Private Watch metadata changed during verification')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path)
    for name in ('version', 'build', 'app-digest', 'codec-digest'):
        parser.add_argument('--' + name, required=True)
    args = parser.parse_args()
    os.environ['PATH'] = '/usr/bin:/bin:/usr/sbin:/sbin'
    signal.alarm(240)
    verify(args.bundle.absolute(), args.version, args.build, args.app_digest, args.codec_digest)
    print('Private Watch signatures and loading verified. Device and distribution checks remain separate.')
