"""Keep ordinary public kernel clients independent of optional FP executors."""

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
from fp_tools.cases import rejection_markers
from module_layout import declared_imports
from verify_device import inventory


class DeviceInventoryTests(unittest.TestCase):
    def test_coverage_and_rejections(self):
        cases = list(inventory())
        paths = [ROOT / name for _, name in cases]
        self.assertEqual(len(set(paths)), len(paths))
        self.assertTrue(set((ROOT / 'tests/device').rglob('*.mojo')) <= set(paths))
        for group, name in cases:
            self.assertEqual(group == 'rejection', bool(rejection_markers(ROOT / name)), name)

    def test_scan_alias_check_uses_the_same_native_client(self):
        for name in ('rejections/scan_output_alias.mojo', 'test_scan_native.mojo'):
            self.assertIn('support.recurrence', declared_imports(ROOT / 'tests/device' / name))

    def test_direct_clients_exercise_public_fp_without_adapters(self):
        clients = [ROOT / name for group, name in inventory() if group == 'direct']
        self.assertIn(ROOT / 'docs/examples/device/run.mojo', clients)
        for path in clients + [ROOT / 'docs/examples/device/core.mojo']:
            for name in declared_imports(path):
                self.assertNotIn(name.split('.')[0], {'_fp_gpu', 'fp_gpu'}, path)
                if name.startswith('fp.'):
                    self.assertFalse(any(p.startswith('_') for p in name.split('.')), path)
        for path in clients:
            self.assertIn('DeviceContext', path.read_text(), path)
