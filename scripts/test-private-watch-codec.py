# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Reject substitution of a private codec and any change to its reviewed boundary."""
import hashlib
import importlib.util
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import unittest
from unittest.mock import call, patch

spec = importlib.util.spec_from_file_location('codec', Path(__file__).with_name('check-private-watch-codec.py'))
codec = importlib.util.module_from_spec(spec)
spec.loader.exec_module(codec)
pair_spec = importlib.util.spec_from_file_location('pair', Path(__file__).with_name('qualify-private-watch-pair.py'))
pair = importlib.util.module_from_spec(pair_spec)
pair_spec.loader.exec_module(pair)


class PrivateBuildTests(unittest.TestCase):
    def setUp(self):
        silence = patch('builtins.print')
        silence.start()
        self.addCleanup(silence.stop)

    def test_private_worker_limit(self):
        for jobs in (None, '1', '2', '', '0', '3', '1 --other-option'):
            with self.subTest(jobs=jobs), patch.object(subprocess, 'Popen') as launch, \
                    patch.dict(os.environ, {} if jobs is None else {'VAPOR_WATCH_CODEC_JOBS': jobs}, clear=True):
                launch.return_value.wait.return_value = 0
                if jobs not in (None, '1', '2'):
                    with self.assertRaises(SystemExit):
                        codec.build_browser('tool', cwd='scratch')
                    launch.assert_not_called()
                    continue
                codec.build_browser('tool', cwd='scratch')
                launch.assert_called_once_with(['tool', '-j', jobs or '2'], cwd='scratch', stdin=subprocess.DEVNULL,
                                               start_new_session=True)
                launch.return_value.wait.assert_called_once_with(timeout=600)

    def test_release_build_timeout_cleans_just_its_group_and_fails(self):
        with patch.object(subprocess, 'Popen') as launch, patch.object(os, 'killpg') as kill, \
                patch.dict(os.environ, {'VAPOR_WATCH_CODEC_JOBS': '1'}):
            process = launch.return_value
            process.pid = 111
            process.returncode = None
            process.wait.side_effect = [subprocess.TimeoutExpired('tool', 600), -9]
            with self.assertRaisesRegex(SystemExit, 'timed out after 600 seconds'):
                codec.build_browser('tool', cwd='scratch')
            kill.assert_called_once_with(111, signal.SIGKILL)
            self.assertEqual(process.wait.call_args_list, [call(timeout=600), call(timeout=5)])

    def test_interruption_after_reap_cannot_signal_a_reused_pid(self):
        with patch.object(subprocess, 'Popen') as launch, patch.object(os, 'killpg') as kill, \
                patch.dict(os.environ, {'VAPOR_WATCH_CODEC_JOBS': '1'}):
            launch.return_value.returncode = 0
            launch.return_value.wait.side_effect = KeyboardInterrupt
            with self.assertRaises(KeyboardInterrupt):
                codec.build_browser('tool', cwd='scratch')
            kill.assert_not_called()


class PairedProductTests(unittest.TestCase):
    def test_exact_transport_inputs_include_every_filename_and_the_encoder(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            folder = root / 'Vendor/VaporTabLink'
            folder.mkdir(parents=True)
            encoder = root / 'TabWatchEncoder.swift'
            source = folder / 'TabWatch.swift'
            archive = root / 'libvapor_app_core.a'
            for file in (source, encoder, archive):
                file.write_bytes(b'original')
            with patch.object(pair, 'TAB_LINK', pair.source_hash(folder, encoder)), \
                    patch.object(pair, 'ARCHIVE', hashlib.sha256(b'original').hexdigest()):
                pair.check_inputs(root, encoder, root)
                for file in (source, encoder, archive):
                    file.write_bytes(b'changed')
                    with self.assertRaises(SystemExit):
                        pair.check_inputs(root, encoder, root)
                    file.write_bytes(b'original')
                source.rename(folder / 'Extra.swift')
                with self.assertRaises(SystemExit):
                    pair.check_inputs(root, encoder, root)

    def test_only_two_independent_files_may_be_signed_in_the_rehearsal(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app = root / 'MacOS/vapor-browser'
            library = root / 'Frameworks' / codec.NAME
            for file in (app, library):
                file.parent.mkdir()
                file.touch()
            pair.check_layout(root, codec.NAME)
            extra = library.with_name('Extra.dylib')
            extra.touch()
            with self.assertRaises(SystemExit):
                pair.check_layout(root, codec.NAME)
            extra.unlink()
            library.unlink()
            with self.assertRaises(SystemExit):
                pair.check_layout(root, codec.NAME)
            library.symlink_to(app)
            with self.assertRaises(SystemExit):
                pair.check_layout(root, codec.NAME)
            library.unlink()
            library.hardlink_to(app)
            with self.assertRaises(SystemExit):
                pair.check_layout(root, codec.NAME)

    def test_missing_runtime_extra_rights_or_different_identifier_fail(self):
        metadata = ('Identifier=town.vapor.browser\nTeamIdentifier=not set\nSignature=adhoc\n'
                    'CodeDirectory v=20500 size=441 flags=0x10002(adhoc,runtime) hashes=8+2\n')
        pair.check_signature(metadata, pair.APP_ID, '')
        for mutation, rights in [(metadata, '<plist/>'), (metadata.replace('runtime', 'unexpected'), ''),
                                 (metadata.replace('not set', 'other'), ''),
                                 (metadata.replace(pair.APP_ID, pair.CODEC_ID), ''), (metadata + metadata, '')]:
            with self.assertRaises(SystemExit):
                pair.check_signature(mutation, pair.APP_ID, rights)

    def test_reject_unexpected_codec_or_transport_entry_points(self):
        pair.check_symbols(pair.CODEC_IMPORTS, pair.WATCH)
        for imported, exported in [(pair.CODEC_IMPORTS[:-1], pair.WATCH), (pair.CODEC_IMPORTS, pair.WATCH[:-1]),
                                   (pair.CODEC_IMPORTS + ['_VTCompressionSessionCreate'], pair.WATCH),
                                   (pair.CODEC_IMPORTS, pair.WATCH + ['_vapor_watch_other']),
                                   (pair.CODEC_IMPORTS + ['_VaporWatchCodecOther'], pair.WATCH)]:
            with self.assertRaises(SystemExit):
                pair.check_symbols(imported, exported)

    def test_search_paths_must_be_unambiguous(self):
        command = 'cmd LC_RPATH\ncmdsize 32\npath /usr/lib/swift (offset 12)\n'
        self.assertEqual(pair.paths(command), [pair.SWIFT])
        for metadata in (command * 2, command.replace('path ', 'unknown ')):
            with self.assertRaises(SystemExit):
                pair.paths(metadata)


class CodecTests(unittest.TestCase):
    def test_only_a_fixed_adjacent_library_can_supply_the_codec(self):
        standard = ['/usr/lib/libSystem.B.dylib', '/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit',
                    '@rpath/Sparkle.framework/Versions/B/Sparkle']
        codec.check_loader(standard + [codec.LOAD])
        for extra in ([], ['@rpath/' + codec.NAME], [codec.LOAD, codec.LOAD],
                      [codec.LOAD, '/tmp/patch.dylib'], [codec.LOAD, '/usr/lib/../../tmp/patch.dylib']):
            with self.subTest(extra=extra), self.assertRaises(SystemExit):
                codec.check_loader(standard + extra)

    def test_symbol_pins_ignore_order_but_reject_added_missing_and_duplicate_names(self):
        digest = hashlib.sha256(b'_encode\n_pixels\n').hexdigest()
        codec.check_lines('symbols', ['_pixels', '_encode'], digest)
        for values in (['_encode'], ['_encode', '_pixels', '_socket'], ['_encode', '_pixels', '_pixels']):
            with self.subTest(values=values), self.assertRaises(SystemExit):
                codec.check_lines('symbols', values, digest)

    def test_source_changes_and_linked_inputs_stop_staging(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / 'Sources/VaporTabLink'
            source.mkdir(parents=True)
            target = source / 'TabWatchEncoder.swift'
            for index, linked in enumerate((False, True)):
                scratch = root / str(index)
                scratch.mkdir()
                if linked:
                    target.rename(source / 'other.swift')
                    target.symlink_to(source / 'other.swift')
                else:
                    target.write_text('import Network\n')
                with self.assertRaisesRegex(SystemExit, 'TabWatchEncoder'):
                    codec.stage(scratch, root)

    def test_paired_header_and_module_are_separate_pinned_app_inputs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / 'paired'
            source.mkdir()
            header = source / 'vapor_watch_paired.h'
            module = source / 'module.modulemap'
            header.write_bytes(b'test-only')
            module.write_bytes(b'module VaporWatchPairedTransport { header "vapor_watch_paired.h" export * }\n')
            with self.assertRaisesRegex(SystemExit, 'paired Watch header'):
                codec.paired_headers(root)
            with patch.dict(codec.paired_headers.__globals__, PAIRED_HEADER=hashlib.sha256(header.read_bytes()).hexdigest()):
                original = module.read_bytes()
                module.write_bytes(original + b'module Other { }\n')
                with self.assertRaisesRegex(SystemExit, 'module definition'):
                    codec.paired_headers(root)
                module.write_bytes(original)
                copied = codec.paired_headers(root)
                self.assertEqual((copied / header.name).read_bytes(), header.read_bytes())
                self.assertEqual((copied / module.name).read_bytes(), original)
                header.rename(source / 'external')
                header.symlink_to(source / 'external')
                with self.assertRaisesRegex(SystemExit, 'Linked'):
                    codec.paired_headers(root)

    def test_rejection_must_be_for_exactly_the_private_markers(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / 'vapor-browser'
            app.touch()
            reason = f'{app}: contains VaporWatchCodec'
            metadata = 'cmd LC_BUILD_VERSION\ncmdsize 32\nplatform 1\nminos 14.0\n'
            for reasons in ([reason], [], [reason, f'{app}: contains VTCompressionSessionCreate'], ['nm failed']):
                with patch.object(codec, 'run', side_effect=['arm64', metadata, '']), \
                        patch.dict(codec.FENCE, binary_errors=lambda path: reasons):
                    if reasons == [reason]:
                        codec.verify_binary(app, {'VaporWatchCodec'})
                    else:
                        with self.assertRaises(SystemExit):
                            codec.verify_binary(app, {'VaporWatchCodec'})


if __name__ == '__main__':
    unittest.main()
