#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Exercise the staged verifier without requiring a signing key or a device."""
import hashlib
import importlib.util
import os
from pathlib import Path
import plistlib
import runpy
import tempfile
import unittest
from unittest.mock import Mock, patch


spec = importlib.util.spec_from_file_location('audit', Path(__file__).with_name('check-staged-watch.py'))
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)
lab = runpy.run_path(str(Path(__file__).with_name('rehearse-private-watch.py')))
device = runpy.run_path(str(Path(__file__).with_name('check-private-watch-stage.py')))


class StagedWatchTests(unittest.TestCase):
    def package(self, work):
        contents = Path(work) / 'VaporBrowser.app/Contents'
        for name in ('_CodeSignature', 'Resources'):
            (contents / name).mkdir(parents=True)
        for name in ('Info.plist', 'CodeResources'):
            (contents / name).write_bytes(b'signed')
        for name in audit.PROGRAMS:
            path = contents / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'binary')
            path.chmod(0o755)
        for name, target in audit.LINKS.items():
            if name != audit.FRAMEWORK + 'Versions/Current':
                destination = contents / audit.SPARKLE / Path(name).name
                if not destination.exists():
                    destination.mkdir()
            (contents / name).symlink_to(target)
        return contents

    def test_only_an_adjacent_private_copy_and_reviewed_framework_links(self):
        for change in ('absent', 'elsewhere', 'hardlink', 'symlink', 'swapped', 'framework'):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as root:
                c = self.package(root)
                self.assertEqual(audit.layout(c.parent), c)
                codec = c / audit.LIBRARY
                if change == 'framework':
                    current = c / audit.FRAMEWORK / 'Versions/Current'
                    current.unlink()
                    current.symlink_to('../../..')
                elif change == 'swapped':
                    codec.write_bytes(b'substituted')
                    with self.assertRaises(SystemExit):
                        audit.digest(codec, hashlib.sha256(b'binary').hexdigest())
                    continue
                else:
                    other = Path(root) / 'outside'
                    codec.rename(other)
                    if change == 'elsewhere':
                        other.rename(c / 'Resources' / codec.name)
                    elif change == 'hardlink':
                        os.link(other, codec)
                    elif change == 'symlink':
                        codec.symlink_to(other)
                with self.assertRaises(SystemExit):
                    audit.layout(c.parent)

    def test_public_and_private_packages_cannot_replace_the_staged_pair(self):
        with tempfile.TemporaryDirectory() as folder:
            c = self.package(folder)
            codec = c / audit.LIBRARY
            codec.unlink()
            self.assertEqual(audit.inventory(c.parent, 'VaporBrowser.app', ticket=True, codec=False), c)
            with self.assertRaises(SystemExit):
                audit.layout(c.parent)
            codec.write_bytes(b'codec')
            codec.chmod(0o755)
            with self.assertRaises(SystemExit):
                audit.inventory(c.parent, 'VaporBrowser.app', ticket=True, codec=False)
            (c / 'CodeResources').unlink()
            with self.assertRaises(SystemExit):
                audit.layout(c.parent)
            private = c.parent.rename(Path(folder) / lab['LAB'])
            audit.inventory(private, lab['LAB'], ticket=False, codec=True)
            with self.assertRaises(SystemExit):
                audit.layout(private)
            renamed = private.rename(c.parent)
            with self.assertRaisesRegex(SystemExit, 'Unexpected staged package layout'):
                audit.layout(renamed)
            # Even the expected names, a placeholder ticket and matching
            # digests cannot substitute the lab identity for a release.
            (c / 'CodeResources').write_bytes(b'placeholder')
            (c / 'Info.plist').write_bytes(plistlib.dumps({
                'CFBundleIdentifier': lab['ID'], 'VaporOfficialRelease': False,
            }))
            self.assertEqual(audit.layout(renamed), c)
            with patch.object(audit, 'signature') as signature:
                with self.assertRaisesRegex(SystemExit, 'Unexpected release identity'):
                    audit.verify(renamed, lab['VERSION'], lab['BUILD'],
                                 hashlib.sha256(b'binary').hexdigest(), hashlib.sha256(b'codec').hexdigest())
                signature.assert_not_called()

    def test_private_device_requires_the_signed_role_and_only_local_settings(self):
        with tempfile.TemporaryDirectory() as folder:
            contents = self.package(folder)
            info = contents / 'Info.plist'
            executable = contents / audit.APP
            program = b'\0'.join(audit.CODEC['PRIVATE_POLICY'])
            executable.write_bytes(program)
            args = (contents.parent, lab['VERSION'], lab['BUILD'],
                    hashlib.sha256(program).hexdigest(), hashlib.sha256(b'binary').hexdigest())
            expected = device['expected_metadata'](lab['VERSION'], lab['BUILD'])
            self.assertEqual(expected['CFBundleIdentifier'], audit.PAIR['APP_ID'])
            self.assertEqual(expected['NSBonjourServices'], [audit.TAB_SERVICE, audit.WATCH_SERVICE])
            info.write_bytes(plistlib.dumps(expected))
            checks = Mock()
            with patch.dict(device['AUDIT'], verify_programs=checks):
                device['verify'](*args)
                checks.assert_called_once_with(contents.parent, contents, *args[-2:], private=True)
                with self.assertRaisesRegex(SystemExit, 'Unexpected release identity'):
                    audit.verify(*args)
                for key, value in (
                    ('CFBundleIdentifier', lab['ID']), ('CFBundleVersion', '1'),
                    ('CFBundleURLTypes', []), ('CFBundleDocumentTypes', []), ('LSEnvironment', {}),
                    ('SUEnableAutomaticChecks', True), ('SUAutomaticallyUpdate', True),
                    ('SUFeedURL', 'https://example.test/'), ('SUPublicEDKey', 'key'),
                    ('VaporOfficialRelease', True), ('VaporOfficialRelease', 0),
                    ('NSBonjourServices', [audit.TAB_SERVICE]), ('NSLocalNetworkUsageDescription', ''),
                    ('NSAppTransportSecurity', {'NSAllowsArbitraryLoads': True}),
                ):
                    with self.subTest(key=key), self.assertRaisesRegex(SystemExit, 'private Watch metadata'):
                        info.write_bytes(plistlib.dumps({**expected, key: value}))
                        device['verify'](*args)
                self.assertEqual(checks.call_count, 1)
                info.write_bytes(plistlib.dumps(expected))
                checks.side_effect = lambda *_, **kwargs: info.write_bytes(b'changed')
                with self.assertRaisesRegex(SystemExit, 'metadata changed'):
                    device['verify'](*args)
                info.write_bytes(plistlib.dumps(expected))
                executable.write_bytes(b'replacement')
                with self.assertRaisesRegex(SystemExit, 'differs from its review'):
                    device['verify'](*args)

    def test_private_device_refuses_update_entry_points_and_telemetry(self):
        with tempfile.TemporaryDirectory() as folder:
            contents = self.package(folder)
            executable = contents / audit.APP
            policy = audit.CODEC['PRIVATE_POLICY']
            for absent in policy:
                executable.write_bytes(b''.join(line for line in policy if line != absent))
                with self.assertRaisesRegex(SystemExit, 'Missing private Watch policy'):
                    audit.CODEC['private_runtime'](executable)
            for marker in (b'_OBJC_CLASS_$_SPUStandardUpdaterController', b'checkForUpdateInformation',
                           b'startUpdater', b'PendingDesktopRelaunchVersion', b'appcast.xml',
                           b'VaporOfficialRelease', b'/bin/launchctl'):
                with self.subTest(marker=marker), self.assertRaisesRegex(SystemExit, 'Unexpected updater'):
                    executable.write_bytes(b'\0'.join((*policy, marker)))
                    audit.CODEC['private_runtime'](executable)

    def test_only_private_linkage_accepts_the_private_marker_set(self):
        for private in (False, True):
            runtime = Mock()
            binary = Mock(side_effect=SystemExit('stop after marker check'))
            with self.subTest(private=private), patch.dict(audit.CODEC, verify_codec=Mock(),
                    verify_binary=binary, private_runtime=runtime):
                with self.assertRaisesRegex(SystemExit, 'stop after marker check'):
                    audit.verify_linkage('app', 'codec', private=private)
            expected = {'VaporWatchCodec', *audit.PAIR['WATCH']}
            if private:
                runtime.assert_called_once_with('app')
                expected.update(item.decode() for item in audit.CODEC['PRIVATE_POLICY'])
            else:
                runtime.assert_not_called()
            binary.assert_called_once_with('app', expected)

    def test_rehearsal_refuses_unpinned_archives_before_extraction(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            archive = root / 'public-release.zip'
            archive.write_bytes(b'substituted')

            def cannot_extract(*args):
                self.fail('Used unverified archive')

            with self.assertRaisesRegex(SystemExit, 'length'):
                lab['public_contents'](archive, root, cannot_extract)
            inputs = lab['public_contents'].__globals__
            with patch.dict(inputs, ZIP_SIZE=archive.stat().st_size, ARCHIVE='0' * 64):
                with self.assertRaisesRegex(SystemExit, 'differs from its review'):
                    lab['public_contents'](archive, root, cannot_extract)
                (root / 'linked').symlink_to(archive)
                with self.assertRaisesRegex(SystemExit, 'private copy'):
                    lab['public_contents'](root / 'linked', root, cannot_extract)

    def test_resources_cannot_conceal_code(self):
        with tempfile.TemporaryDirectory() as root:
            c = self.package(root)
            file = c / 'Resources/stowaway'
            file.write_text('extra')
            file.chmod(0o755)
            with self.assertRaises(SystemExit):
                audit.layout(c.parent)
            file.chmod(0o644)
            for magic in audit.MAGIC:
                file.write_bytes(magic + b'payload')
                with self.assertRaises(SystemExit):
                    audit.layout(c.parent)

    def test_signatures_require_team_role_runtime_timestamp_and_ticket(self):
        identity = audit.PAIR['APP_ID']
        info = (f'Identifier={identity}\nTeamIdentifier={audit.TEAM}\n'
                'CodeDirectory v=20500 size=91486 flags=0x10000(runtime) hashes=2852+3 location=embedded\n'
                'Timestamp=Thu Dec 17 15:12:00 2026\nNotarization Ticket=stapled\n')
        audit.signing_info(info, identity, '', True)
        for invalid in (info.replace(audit.TEAM, 'other'), info.replace(identity, audit.PAIR['CODEC_ID']),
                        info.replace('0x10000(runtime)', '0x10002(adhoc,runtime)'), info + info,
                        info.replace('Timestamp=', 'Signed Time='), info.replace('stapled', 'none')):
            with self.assertRaises(SystemExit):
                audit.signing_info(invalid, identity, '', True)
        downloader = 'org.sparkle-project.DownloaderService'
        details = info.replace(identity, downloader)
        audit.signing_info(details, downloader, '[Dict]\n', False)
        for text, name in [(info, identity), (details, downloader)]:
            for right in ['com.apple.security.cs.disable-library-validation', 'com.apple.security.get-task-allow']:
                with self.assertRaises(SystemExit):
                    audit.signing_info(text, name, '[Dict]\n' + right, False)

    def test_every_architecture_requires_an_apple_developer_id(self):
        with patch.object(audit.subprocess, 'run') as call, patch.object(audit, 'signing_info') as info:
            audit.signature(Path('/fixture'), audit.PAIR['APP_ID'], ['arm64', 'x86_64'], ticket=True)
            verify = call.call_args_list[0].args[0]
            self.assertTrue({'--strict', '--verify', '--all-architectures', '--deep'} <= set(verify))
            policy = next(arg for arg in verify if arg.startswith('-R='))
            for expected in ('anchor apple generic', audit.TEAM, '100.6.1.13', '100.6.2.6',
                             'disable-library-validation', 'get-task-allow', audit.PAIR['APP_ID']):
                self.assertIn(expected, policy)
            self.assertEqual(info.call_count, 2)
            self.assertEqual([args.args[0][-2] for args in call.call_args_list[1:]],
                             ['arm64', 'arm64', 'x86_64', 'x86_64'])
            self.assertTrue(all(args.kwargs['check'] and args.kwargs['timeout'] for args in call.call_args_list))

    def test_loader_requires_exact_strong_path_without_search_overrides(self):
        def rpath(path):
            return f'cmd LC_RPATH\ncmdsize 32\npath {path} (offset 12)\n'
        for library in [True, False]:
            command = 'LC_ID_DYLIB' if library else 'LC_LOAD_DYLIB'
            data = f"cmd {command}\ncmdsize 96\nname {audit.CODEC['LOAD']} (offset 24)\n" + rpath('/usr/lib/swift')
            if not library:
                data += rpath('@executable_path/../Frameworks')
            audit.loader(data, library=library)
            for invalid in (data.replace(command, 'LC_LOAD_WEAK_DYLIB'), data + rpath('/tmp/foreign'),
                            data.replace('@loader_path', '@rpath'), data + 'cmd LC_DYLD_ENVIRONMENT\n', data + data):
                with self.assertRaises(SystemExit):
                    audit.loader(invalid, library=library)

    def test_release_cannot_redirect_updates_or_change_permissions(self):
        metadata = dict(CFBundleIdentifier='town.vapor.browser', CFBundleExecutable='vapor-browser',
                        CFBundleShortVersionString='0.13.4', CFBundleVersion='64', LSMinimumSystemVersion='14.0',
                        SUPublicEDKey='xGTS/XMx40zx4cg4pYuaosFSzpG27wYBP2C+2ik7i44=',
                        SUFeedURL='https://github.com/vaportown/vapor-browser/releases/latest/download/appcast.xml',
                        NSBonjourServices=['_vapor-tab._tcp', '_vapor-watch._tcp'],
                        NSLocalNetworkUsageDescription=audit.WATCH_USAGE, VaporOfficialRelease=True)
        audit.metadata(metadata, '0.13.4', '64')
        with tempfile.TemporaryDirectory() as folder:
            contents = self.package(folder)
            (contents / 'Info.plist').write_bytes(plistlib.dumps(metadata))
            for message in audit.CODEC['PRIVATE_POLICY']:
                (contents / audit.APP).write_bytes(message)
                with self.assertRaisesRegex(SystemExit, 'Unexpected private Watch build'):
                    audit.verify(contents.parent, '0.13.4', '64',
                                 hashlib.sha256(message).hexdigest(), hashlib.sha256(b'binary').hexdigest())
        template = dict(metadata, CFBundleShortVersionString=lab['VERSION'], CFBundleVersion=lab['BUILD'],
                        NSBonjourServices=['_vapor-tab._tcp'], NSLocalNetworkUsageDescription=audit.TAB_USAGE,
                        CFBundleURLTypes=[{'CFBundleURLSchemes': ['https']}], SUAutomaticallyUpdate=True)
        private = lab['private_info'](template)
        self.assertEqual(private['NSBonjourServices'], metadata['NSBonjourServices'])
        self.assertEqual(private['NSLocalNetworkUsageDescription'], metadata['NSLocalNetworkUsageDescription'])
        self.assertEqual(template['NSBonjourServices'], ['_vapor-tab._tcp'])
        with self.assertRaisesRegex(SystemExit, 'shared tab and Watch'):
            audit.metadata(template, lab['VERSION'], lab['BUILD'])
        for extra in ('_vapor-watch._tcp', '_other._tcp'):
            with self.assertRaisesRegex(SystemExit, 'local discovery'):
                lab['private_info'](dict(template, NSBonjourServices=template['NSBonjourServices'] + [extra]))
            with self.assertRaisesRegex(SystemExit, 'shared tab and Watch'):
                audit.metadata(dict(metadata, NSBonjourServices=metadata['NSBonjourServices'] + [extra]),
                               '0.13.4', '64')
        with self.assertRaisesRegex(SystemExit, 'local discovery'):
            lab['private_info'](dict(template, NSLocalNetworkUsageDescription=''))
        self.assertTrue(template['VaporOfficialRelease'])
        self.assertNotEqual(private['CFBundleIdentifier'], template['CFBundleIdentifier'])
        self.assertFalse(private['VaporOfficialRelease'])
        self.assertFalse(private['SUAutomaticallyUpdate'] or private['SUEnableAutomaticChecks'])
        for key in ('CFBundleURLTypes', 'SUFeedURL', 'SUPublicEDKey'):
            self.assertNotIn(key, private)
        with self.assertRaises(SystemExit):
            audit.metadata(private, lab['VERSION'], lab['BUILD'])
        with self.assertRaises(SystemExit):
            lab['private_info'](private)
        for key in metadata:
            changed = dict(metadata)
            changed[key] = 1 if key == 'VaporOfficialRelease' else 'substituted'
            with self.assertRaises(SystemExit):
                audit.metadata(changed, '0.13.4', '64')


if __name__ == '__main__':
    unittest.main()
