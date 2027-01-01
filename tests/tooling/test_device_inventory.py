"""Keep ordinary public kernel clients independent of optional FP executors."""

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
from fp_tools.cases import rejection_markers
from module_layout import declared_imports
from verify_device import case_label, inventory


class DeviceInventoryTests(unittest.TestCase):
    def test_clients_have_disjoint_output_paths(self):
        labels = [case_label(group, name, 'source', 0) for group, name in inventory()]
        self.assertEqual(len(set(labels)), len(labels))

    def test_coverage_and_rejections(self):
        cases = list(inventory())
        paths = [ROOT / name for _, name in cases]
        self.assertEqual(len(set(paths)), len(paths))
        self.assertTrue(set((ROOT / 'tests/device').rglob('*.mojo')) <= set(paths))
        for group, name in cases:
            self.assertEqual(group == 'rejection', bool(rejection_markers(ROOT / name)), name)

    def test_tensor_clients_use_the_public_entry_point(self):
        for client in ('selection', 'ordered', 'jobs', 'device', 'host'):
            imports = declared_imports(ROOT / 'experiments/numax' / (client + '.mojo'))
            self.assertIn('fp.numax', imports, client)
            self.assertFalse(any(name.startswith(('fp.numax.', 'fp_numax', 'fp_gpu', '_fp_gpu'))
                                 for name in imports), client)

    def test_direct_clients_exercise_public_fp_without_adapters(self):
        clients = [ROOT / name for group, name in inventory() if group == 'direct']
        for example in ('run', 'elementwise_kernel'):
            self.assertIn(ROOT / f'docs/examples/device/{example}.mojo', clients)
        for path in clients + [ROOT / 'docs/examples/device/core.mojo']:
            for name in declared_imports(path):
                self.assertFalse(name == 'fp.numax' or name.startswith('fp.numax.'), path)
                self.assertNotIn(name.split('.')[0], {'_fp_gpu', 'fp_gpu', 'fp_numax', 'numax'}, path)
                if name.startswith('fp.'):
                    self.assertFalse(any(p.startswith('_') for p in name.split('.')), path)
        for path in clients:
            self.assertIn('DeviceContext', path.read_text(), path)
