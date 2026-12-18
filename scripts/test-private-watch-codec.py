# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Reject substitution of a private codec and any change to its reviewed boundary."""
import hashlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('codec', Path(__file__).with_name('check-private-watch-codec.py'))
codec = importlib.util.module_from_spec(spec)
spec.loader.exec_module(codec)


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
