"""Regression tests for check-remote-view-fence.py: each way the fence can move fails it."""
import copy
import importlib.util
from pathlib import Path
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

    def tree(self, files):
        root = Path(tempfile.mkdtemp())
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

    def test_binary_with_fenced_strings_fails(self):
        root = self.tree({'bin': 'header town.vapor.view trailer'})
        self.assertTrue(fence.binary_errors(root / 'bin'))


if __name__ == '__main__':
    unittest.main()
