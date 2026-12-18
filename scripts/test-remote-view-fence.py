# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Regression tests for check-remote-view-fence.py: each way the fence can move fails it."""
import copy
import importlib.util
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('fence', Path(__file__).with_name('check-remote-view-fence.py'))
fence = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fence)

DEFINE = {'tool': 'swift', 'kind': {'define': {'_0': fence.FLAG}}, 'condition': {'config': 'debug', 'platformNames': []}}
PACKAGE = {
    'products': [{'name': 'vapor-browser', 'targets': ['VaporBrowser']}],
    'targets': [
        {'name': 'VaporBrowser', 'type': 'executable', 'dependencies': [{'byName': ['VaporBrowserCore', None]}]},
        {'name': fence.TARGET, 'type': 'regular', 'dependencies': [], 'settings': [DEFINE]},
        {'name': fence.TESTS, 'type': 'test', 'dependencies': [{'byName': [fence.TARGET, None]}]},
    ],
}
FENCED = '#if VAPOR_REMOTE_VIEW_LAB\nimport AppKit\npublic final class RemoteViewInjector {}\n#endif\n'


class FenceTests(unittest.TestCase):
    def test_package_fence(self):
        self.assertEqual(fence.package_errors(PACKAGE), [])
        linked = copy.deepcopy(PACKAGE)
        linked['targets'][0]['dependencies'].append({'byName': [fence.TARGET, None]})
        shipped = copy.deepcopy(PACKAGE)
        shipped['products'].append({'name': 'lab', 'targets': [fence.TARGET]})
        always = copy.deepcopy(PACKAGE)
        always['targets'][1]['settings'] = [{**DEFINE, 'condition': None}]
        missing = copy.deepcopy(PACKAGE)
        missing['targets'][1]['settings'] = []
        for package in (linked, shipped, always, missing):
            self.assertTrue(fence.package_errors(package))

    def test_private_watch_modules_and_defines_stay_out_of_products(self):
        for name in ('VaporWatchCodec', 'VaporWatchTransport', 'VaporWatchPairedTransport'):
            package = copy.deepcopy(PACKAGE)
            package['targets'].append({'name': name, 'type': 'binary'})
            self.assertTrue(any(name in e for e in fence.package_errors(package)))
        for flag in ('VAPOR_BROWSER_PRIVATE_WATCH', 'VAPOR_PRIVATE_TAB_CONTROL', 'VAPOR_PRIVATE_PAIRED_WATCH'):
            for kind in ({'define': {'_0': flag}}, {'unsafeFlags': {'_0': ['-D' + flag]}}):
                package = copy.deepcopy(PACKAGE)
                package['targets'][0]['settings'] = [{'tool': 'swift', 'kind': kind}]
                self.assertTrue(any(flag in e for e in fence.package_errors(package)))

    def test_private_library_load_and_transport_fail_even_without_encoder_symbols(self):
        for marker in ('@rpath/libVaporWatchCodec.dylib', '@loader_path/../Frameworks/libVaporWatchCodec.dylib',
                       'Private Watch builds do not check for updates.',
                       'Private Watch builds cannot manage the installed service or telemetry.',
                       'VaporWatchTransport', 'VaporWatchPairedTransport',
                       '_vapor_watch_new', '_vapor_watch_step', '_vapor_watch_free', '_vapor_watch_paired_new'):
            root = self.tree({'app': marker})
            # A failed nm on synthetic data cannot count as a match.
            self.assertTrue(any('contains ' in e for e in fence.binary_errors(root / 'app')), marker)

    def tree(self, files):
        root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, root)
        for name, text in files.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        return root

    def test_sources_are_wrapped_and_never_named_by_callers(self):
        fenced = f'Sources/{fence.TARGET}/RemoteViewInjector.swift'
        self.assertEqual(fence.source_errors(self.tree({fenced: FENCED, 'Sources/VaporBrowser/main.swift': 'print(1)\n'})), [])
        for files in (
            {fenced: 'import AppKit\n'},
            {fenced: FENCED, 'Sources/VaporBrowser/main.swift': f'import {fence.TARGET}\n'},
            {fenced: FENCED, 'Sources/VaporBrowser/HttpServer.swift': 'let injector = RemoteViewInjector()\n'},
            {fenced: FENCED, 'Sources/VaporBrowserCore/Protocol.swift': 'case "view.input": break\n'},
            {fenced: FENCED, 'skills/vapor-browser/SKILL.md': 'Use townVaporView.\n'},
            {fenced: FENCED.replace('{}', '{ let s = WKWebsiteDataStore.default() }')},
            {fenced: FENCED, f'Tests/{fence.TESTS}/Probe.swift': 'let store = WKWebsiteDataStore(forIdentifier: id)\n'},
            {fenced: FENCED, f'Tests/{fence.TESTS}/Record.swift': 'FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)\n'},
            {fenced: FENCED, f'Tests/{fence.TESTS}/Prefs.swift': 'UserDefaults.standard.set(1, forKey: "k")\n'},
        ):
            self.assertTrue(fence.source_errors(self.tree(files)), files)

    def test_capability_and_shape_probes_fail(self):
        """A review's bypasses: each passed the name-based check."""
        fenced = f'Sources/{fence.TARGET}/RemoteViewInjector.swift'
        for files in (
            # Code in an #else branch compiles in release.
            {fenced: '#if VAPOR_REMOTE_VIEW_LAB\nimport AppKit\n#else\nfunc leak() {}\n#endif\n'},
            # Code between two fenced blocks.
            {fenced: '#if VAPOR_REMOTE_VIEW_LAB\n#endif\nfunc leak() {}\n#if VAPOR_REMOTE_VIEW_LAB\n#endif\n'},
            # Injection copied into a product target under new names.
            {fenced: FENCED, 'Sources/VaporBrowser/Pointer.swift':
                'let e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0, '
                'windowNumber: n, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)\nview.mouseDown(with: e!)\n'},
            # The private selector used from product code.
            {fenced: FENCED, 'Sources/VaporBrowser/Tab.swift': 'let s = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")\n'},
            {fenced: FENCED, 'Sources/VaporBrowser/Window.swift': 'override var isKeyWindow: Bool { true }\n'},
            {fenced: FENCED, 'Sources/VaporBrowserUI/Observer.swift':
                'center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: nil) {}\n'},
            {fenced: FENCED, 'Sources/VaporBrowserUI/Bridge.mm': '[view insertText:@"x" replacementRange:r];\n'},
            {fenced: FENCED, 'Resources/lab.json': '{"world": "town.vapor.view"}\n'},
            {fenced: FENCED, f'Tests/{fence.TESTS}/Probe.swift': 'func leak() {}\n'},
            # The private switch through key-value coding, with and without the underscore.
            {fenced: FENCED, 'Sources/VaporBrowser/Tab.swift': 'webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")\n'},
            {fenced: FENCED, 'Sources/VaporBrowser/Tab.swift': 'webView.setValue(false, forKey: "_windowOcclusionDetectionEnabled")\n'},
            {fenced: FENCED, 'Sources/VaporBrowser/Tab.swift': 'webView.setValue(false, forKey: name)\n'},
            # A key event built from a CGEvent and handed to a view.
            {fenced: FENCED, 'Sources/VaporBrowser/Keys.swift':
                'let e = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: true)\nview.keyDown(with: NSEvent(cgEvent: e!)!)\n'},
            # Posting to the system event stream, in product code and in the fenced code.
            {fenced: FENCED, 'Sources/VaporBrowser/Post.swift': 'event.post(tap: .cghidEventTap)\n'},
            {fenced: FENCED, 'Sources/VaporBrowser/Post.swift': 'CGEventPost(.cghidEventTap, event)\n'},
            {fenced: FENCED.replace('{}', '{ func f(_ e: CGEvent) { e.post(tap: .cgSessionEventTap) } }')},
            {fenced: FENCED.replace('{}', '{ func f() { NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { _ in } } }')},
            {fenced: FENCED, f'Tests/{fence.TESTS}/Probe.swift': '#if VAPOR_REMOTE_VIEW_LAB\nlet e = AXUIElementCreateSystemWide()\n#endif\n'},
            # A selector built from pieces at run time.
            {fenced: FENCED, 'Sources/VaporBrowser/Sel.swift': 'let s = NSSelectorFromString("insert" + "Text:replacementRange:")\n'},
            {fenced: FENCED, 'Sources/VaporBrowser/Sel.swift': 'let s = sel_registerName("_set" + "WindowOcclusion" + "DetectionEnabled:")\n'},
        ):
            self.assertTrue(fence.source_errors(self.tree(files)), files)
        nested = '#if VAPOR_REMOTE_VIEW_LAB\n#if os(macOS)\nlet a = 1\n#else\nlet a = 2\n#endif\n#endif\n'
        self.assertIsNone(fence.wrapper_error(nested))

    def test_binary_with_fenced_strings_or_capabilities_fails(self):
        for text in ('header town.vapor.view trailer', 'sel _setWindowOcclusionDetectionEnabled: end',
                     'kvc windowOcclusionDetectionEnabled end', 'CGEventPost',
                     'x insertText:replacementRange: y', 'VTCompressionSessionCreate'):
            root = self.tree({'bin': text})
            self.assertTrue(fence.binary_errors(root / 'bin'), text)

    @unittest.skipUnless(shutil.which('cc') and shutil.which('nm'), 'needs a C compiler and nm')
    def test_symbols_are_read_with_nm(self):
        root = self.tree({'clean.c': 'int vapor_probe_clean = 1;\n', 'lab.c': 'int RemoteViewProbeSymbol = 1;\n'})
        for name in ('clean', 'lab'):
            subprocess.run(['cc', '-c', str(root / f'{name}.c'), '-o', str(root / f'{name}.o')], check=True)
        self.assertEqual(fence.binary_errors(root / 'clean.o'), [])
        self.assertTrue(any('symbols' in error for error in fence.binary_errors(root / 'lab.o')))


if __name__ == '__main__':
    unittest.main()
