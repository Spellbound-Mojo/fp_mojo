"""The import DAG and leaf boundaries are part of the architecture contract."""
import re
import sys
import tempfile
import unittest
from graphlib import TopologicalSorter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
from module_layout import declared_imports, module_imports, module_name
from verify_device import assemble_sources

TENSOR = ROOT / 'src/optional/fp/numax'


def dependencies(root):
    return {module_name(p, root): set(module_imports(p, root))
            for p in (root / 'src/fp').rglob('*.mojo')}


def reachable(graph, start):
    reached, pending = set(), [start]
    while pending:
        module = pending.pop()
        if module in reached:
            continue
        reached.add(module)
        pending.extend(graph.get(module, ()))
    return reached


class ModuleLayerTests(unittest.TestCase):
    def test_example_imports_are_not_dependencies(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'example.mojo'
            path.write_text('"""Client example.\n    from example import run\n"""\n'
                            'def run():\n    """Run the client."""\n    import std.math\n')
            self.assertEqual(declared_imports(path), {'std.math'})

    def test_native_packages_exclude_python_and_experiments(self):
        for package in (ROOT / 'src/fp', TENSOR):
            for path in package.rglob('*.mojo'):
                for name in declared_imports(path):
                    parts = name.split('.')
                    self.assertFalse({'python', 'experiments', 'support', 'tests'} & set(parts), (path, name))
                    self.assertFalse(parts[0].startswith('test_'), (path, name))
                    if 'numax' in parts:
                        self.assertEqual(package, TENSOR, (path, name))
                        self.assertFalse(any(p.startswith('_') for p in parts), (path, name))
                # "from std import python" names only the parent module.
                self.assertNotRegex(path.read_text(), r'(?s)\bfrom\s+std\s+import\s*\(?\s*python\b', path)

    def test_generic_computation_has_no_named_numeric_dispatch(self):
        # Match type comparisons, not typed storage, casts or example inputs.
        # An ABI assertion on a device prefix's count is not a dispatch.
        dtype = r'(?:\bDType)?\.(?:u?int|b?float)\d+\b'
        numeric = rf'(?:\b(?:U?Int|B?Float)\d+\b|{dtype}|Scalar\[\s*{dtype}\s*\])'
        branch = re.compile(
            rf'(?:==|!=)\s*{numeric}|{numeric}\s*(?:==|!=)|\bin\s*[\[(]\s*{numeric}'
        )
        folders = (ROOT / 'src/fp/arrays', ROOT / 'src/fp/iteration', TENSOR)
        files = [p for folder in folders for p in folder.rglob('*.mojo')]
        for path in files:
            lines = (line.partition('#')[0].strip() for line in path.read_text().splitlines())
            code = '\n'.join(line for line in lines if not line.startswith('comptime assert '))
            match = branch.search(code)
            if match:
                self.fail(f'{path.relative_to(ROOT)} dispatches on {match.group()!r}')

    def test_terminal_and_stage_ownership(self):
        graph = dependencies(ROOT)
        self.assertIn('arrays._actions', graph['arrays._execution'])
        self.assertNotIn('arrays._execution', reachable(graph, 'arrays._actions'))
        self.assertNotIn('arrays._actions', reachable(graph, 'arrays._plan'))
        self.assertNotIn('arrays._plan', reachable(graph, 'arrays._actions'))
        self.assertNotIn('arrays._math', reachable(graph, 'arrays._stages'))
        self.assertNotIn('iteration._selection', graph['arrays._stages'])
        self.assertFalse({m for m in reachable(graph, 'iteration._placement')
                          if m.startswith('arrays.')})

    def test_execution_never_times_or_prices_a_job(self):
        graph = dependencies(ROOT)
        self.assertNotIn('arrays._calibration', graph)
        self.assertNotIn('_internal.measurement', graph)
        for package in (ROOT / 'src/fp/arrays', TENSOR):
            for path in package.glob('*.mojo'):
                self.assertNotIn('std.time', declared_imports(path), path)

    def test_tensor_jobs_use_public_max_interfaces(self):
        for path in TENSOR.rglob('*.mojo'):
            for name in declared_imports(path):
                parts = name.split('.')
                if parts[0] in {'max', 'layout', 'algorithm', 'nn'}:
                    self.assertFalse(any(p.startswith('_') for p in parts), (path, name))

    def test_physical_launch_owners_are_explicit(self):
        backend = TENSOR
        owners = {p.stem for p in backend.rglob('*.mojo')
                  if '.enqueue_function[' in p.read_text()}
        self.assertEqual(owners, {'_read'})
        for name in ('_selection', '_ordered', '_scan'):
            imports = declared_imports(backend / (name + '.mojo'))
            self.assertIn('._read', imports)
            self.assertFalse(any(m.startswith('max.gpu') for m in imports))
        self.assertIn('max.algorithm', declared_imports(backend / '_placement.mojo'))
        for name in ('_selection_plan', '_evaluation'):
            module = ROOT / 'src/fp/iteration' / (name + '.mojo')
            self.assertNotIn('WARP_SIZE', module.read_text())
            self.assertNotIn('grid_dim', module.read_text())

    def test_traversals_share_storage_and_field_enumeration_below_matching(self):
        graph = dependencies(ROOT)
        for user in ('adt.algorithms', 'adt.graph', 'matching._engine'):
            self.assertIn('adt._stack', graph[user])
        for user in ('adt.algorithms', 'matching._engine'):
            self.assertIn('adt._fields', graph[user])
        for helper in ('adt._stack', 'adt._fields'):
            self.assertFalse(any(m.startswith('matching.') for m in reachable(graph, helper)))

    def test_all_modules_form_a_dag(self):
        graph = dependencies(ROOT)
        self.assertGreater(len(graph), 50)
        tuple(TopologicalSorter(graph).static_order())

    def test_monoids_stay_below_family_instances(self):
        graph = dependencies(ROOT)
        for consumer in ('algebra.monoids', 'algebra.instances'):
            self.assertIn('iteration._advance', graph[consumer])
        self.assertNotIn('algebra.instances', reachable(graph, 'algebra.monoids'))

    def test_primitive_contracts_stay_below_derived_algebra(self):
        graph = dependencies(ROOT)
        self.assertIn('algebra._primitive_contracts', graph)
        reached = reachable(graph, 'algebra._primitive_contracts')
        derived = {m for m in graph if m.startswith('algebra.')} - {
            'algebra._primitive_contracts', 'algebra.protocols'}
        self.assertFalse(reached & derived)
        self.assertFalse([m for m in reached if m.split('.')[0] in ('functions', 'effects')])

    def test_ordered_iterators_do_not_depend_on_indexed_experiments(self):
        graph = dependencies(ROOT)
        private = {'iteration.' + name for name in
                   ('_sources', '_views', '_properties', '_view_terminals', '_selection',
                    '_selection_plan', '_queries', '_masked', '_cpu_selection',
                    '_count_plan', '_count_policy', '_count_dispatch',
                    '_indexed_count', '_selection_count')}
        private |= {'iteration.' + name for name in (
            '_view_facts', '_selection_views', '_packs', '_pack_policy', '_rank',
            '_lanes', '_cpu_lanes')}
        private.add('_internal.levels')
        self.assertTrue(private <= graph.keys())
        self.assertIn('iteration', graph)
        self.assertFalse(reachable(graph, 'iteration') & private)

    def test_selection_queries_are_independent_of_cpu_traversal(self):
        graph = dependencies(ROOT)
        self.assertFalse(reachable(graph, 'iteration._queries') & {
            'iteration._masked', 'iteration._cpu_selection', 'iteration._count_plan',
            'iteration._indexed_count', 'iteration._view_terminals', 'iteration.terminals',
            'iteration._selection_count'})
        self.assertIn('iteration._queries', graph['iteration._masked'])
        self.assertIn('iteration._selection_plan', graph['iteration._queries'])
        self.assertFalse(reachable(graph, 'iteration._selection') & {
            'iteration._queries', 'iteration._sources', 'iteration._views', 'iteration._masked'})

    def test_static_callbacks_are_independent_of_arrays_and_traversal(self):
        graph = dependencies(ROOT)
        for consumer in ('arrays._stages', 'arrays._math', 'iteration._lanes'):
            self.assertIn('callables._static', graph[consumer])
        for module in reachable(graph, 'callables._static'):
            self.assertNotIn(module.split('.')[0], ('arrays', 'iteration', 'functions'))

    def test_lane_operations_are_independent_of_selection_and_storage(self):
        graph = dependencies(ROOT)
        for consumer in ('iteration._cpu_lanes', 'iteration._selection'):
            self.assertIn('iteration._lanes', graph[consumer])
        self.assertNotIn('iteration._selection', reachable(graph, 'iteration._cpu_lanes'))
        self.assertFalse(reachable(graph, 'iteration._lanes') & {
            'iteration._sources', 'iteration._views', 'iteration._cpu_lanes',
            'iteration._selection', 'iteration._queries', 'iteration._masked',
            'iteration._selection_plan', 'iteration._cpu_selection'})

    def test_selection_plan_does_not_depend_on_storage_or_traversal(self):
        graph = dependencies(ROOT)
        self.assertIn('iteration._selection_plan', graph)
        self.assertFalse(reachable(graph, 'iteration._selection_plan') & {
            'iteration._sources', 'iteration._views', 'iteration._queries', 'iteration._masked',
            '_internal.levels', 'iteration._cpu_selection'})

    def test_experimental_widening_stays_outside_the_library(self):
        graph = dependencies(ROOT)
        self.assertNotIn('iteration._exact_addition', graph)
        policy = ROOT / 'tests/support/exact_addition.mojo'
        self.assertEqual(declared_imports(policy), {'std.sys.info', 'fp.iteration._properties'})
        self.assertIn('iteration._cpu_lanes', graph['iteration._masked'])
        self.assertIn('iteration._cpu_lanes', graph['arrays._actions'])
        self.assertNotIn('iteration._view_terminals', reachable(graph, 'iteration._masked'))

    def test_count_policy_uses_facts_without_reading_or_executing(self):
        graph = dependencies(ROOT)
        self.assertIn('iteration._selection_plan', graph['iteration._count_plan'])
        self.assertFalse(reachable(graph, 'iteration._count_plan') & {
            'iteration._sources', 'iteration._views', 'iteration._queries',
            'iteration._indexed_count', 'iteration._view_terminals',
            'iteration._masked', 'iteration._cpu_selection', 'iteration.terminals'})

    def test_indexed_counting_is_shared_without_host_strategies_or_ordered_folds(self):
        graph = dependencies(ROOT)
        reached = reachable(graph, 'iteration._indexed_count')
        self.assertFalse(reached & {'iteration._rank', 'iteration._packs', 'iteration._pack_policy'})
        self.assertIn('iteration._indexed_count', graph['iteration._selection_count'])
        self.assertIn('iteration._count_dispatch', graph['iteration._queries'])
        self.assertFalse(reached & {
            'iteration.terminals', 'iteration._terminal', 'iteration._queries',
            'iteration._masked', 'iteration._cpu_selection', 'iteration._view_terminals',
            'iteration._views', 'iteration._selection_views'})
        self.assertFalse([m for m in reached if m.startswith('algebra.')])
        self.assertNotIn('iteration._indexed_count', reachable(graph, 'iteration._view_terminals'))
        # Both actual consumers use the lower owner. An unreferenced leaf
        # would pass a negative dependency check without resolving coupling.
        for consumer in ('iteration.terminals', 'algebra.protocols', 'iteration._terminal'):
            self.assertIn('iteration._accumulation', graph[consumer])
        self.assertEqual(graph['iteration._accumulation'], set())
        shared = ROOT / 'experiments/iterator-fusion/indexed_properties.mojo'
        device = ROOT / 'experiments/iterator-fusion/properties_gpu.mojo'
        self.assertIn('support.count_equal', declared_imports(shared))
        self.assertTrue({'fp.iteration._rank', 'fp.iteration._count_dispatch', 'fp.iteration._indexed_count'}
                        <= declared_imports(ROOT / 'tests/support/count_equal.mojo'))
        self.assertIn('indexed_properties', declared_imports(device))

    def test_host_strategy_choice_is_outside_the_query_and_pack_loops(self):
        graph = dependencies(ROOT)
        policy = 'iteration._cpu_selection'
        self.assertIn('iteration._masked', graph[policy])
        self.assertNotIn(policy, reachable(graph, 'iteration._queries'))
        self.assertNotIn(policy, reachable(graph, 'iteration._masked'))
        self.assertNotIn('_internal.levels', reachable(graph, policy))
        for strategy in (policy, 'iteration._masked'):
            self.assertIn('iteration._selection_count', graph[strategy])
        self.assertFalse(reachable(graph, 'iteration._selection_count') & {
            policy, 'iteration._masked', 'iteration._view_terminals', 'iteration.terminals'})

    def test_rank_is_shared_and_independent_of_dispatch(self):
        graph = dependencies(ROOT)
        self.assertIn('iteration._rank', graph['iteration._masked'])
        self.assertIn('iteration._cpu_lanes', graph['iteration._rank'])
        self.assertIn('iteration._packs', graph['iteration._cpu_lanes'])
        self.assertFalse(reachable(graph, 'iteration._rank') & {
            'iteration._pack_policy', 'iteration._cpu_selection', 'iteration._masked',
            'iteration._indexed_count', 'iteration._queries', 'iteration._selection_plan'})
        self.assertFalse(reachable(graph, 'iteration._queries') & {
            'iteration._pack_policy', 'iteration._packs', 'iteration._rank'})

    def test_device_launch_layout_has_no_storage_or_selection_dependency(self):
        graph = dependencies(ROOT)
        self.assertIn('_internal.levels', graph)
        self.assertFalse(reachable(graph, '_internal.levels') & {
            'iteration._queries', 'iteration._sources', 'iteration._views', 'iteration._selection',
            'iteration._selection_plan', 'iteration._masked'})
        source = (ROOT / 'src/fp/_internal/levels.mojo').read_text()
        self.assertNotIn('from max.', source)

    def test_tensor_backend_is_optional_and_independent_of_benchmarks(self):
        for retired in ('fp_gpu', '_fp_gpu', 'fp_numax'):
            self.assertFalse((ROOT / 'src' / retired).exists())
        for path in (ROOT / 'src/fp').rglob('*.mojo'):
            imports = {name.split('.')[0] for name in declared_imports(path)}
            self.assertFalse(imports & {'max', 'layout', 'builtin_kernels', 'numax', 'fp_numax'}, path)

        for path in TENSOR.rglob('*.mojo'):
            for name in declared_imports(path):
                self.assertIn(name.split('.')[0], {'', 'std', 'fp', 'layout', 'max', 'numax'}, path)
                self.assertNotEqual(name, 'std.testing', path)

    def test_parallel_algebra_and_device_transport_have_separate_owners(self):
        graph = dependencies(ROOT)
        witness = 'algebra._parallel'
        self.assertEqual(graph[witness], {'algebra.protocols'})
        self.assertEqual(declared_imports(ROOT / 'tests/support/parallel.mojo'),
                         {'fp.algebra._parallel', 'fp.algebra.monoids', 'fp.algebra.protocols'})
        self.assertNotIn(witness, reachable(graph, 'iteration._selection_plan'))
        backend = TENSOR / '_ordered.mojo'
        imports = declared_imports(backend)
        self.assertIn('fp.algebra._parallel', imports)
        self.assertIn('fp._internal.levels', imports)
        self.assertFalse(any(name.startswith('max.gpu') for name in imports))

    def test_source_capabilities_do_not_require_selection(self):
        graph = dependencies(ROOT)
        self.assertFalse(reachable(graph, 'iteration._sources') & {
            'iteration._views', 'iteration._queries', 'iteration._selection', 'iteration._masked'})
        graph['support.segments'] = {m.removeprefix('fp.') for m in
                                     declared_imports(ROOT / 'tests/support/segments.mojo')}
        self.assertIn('iteration._sources', graph['support.segments'])
        self.assertNotIn('iteration._views', reachable(graph, 'support.segments'))

    def test_generic_views_and_inspected_storage_have_separate_owners(self):
        graph = dependencies(ROOT)
        self.assertEqual(graph['iteration._view_facts'],
                         {'iteration._sources', 'iteration._properties'})
        profile = ROOT / 'tests/support/profile.mojo'
        self.assertEqual(declared_imports(profile),
                         {'fp.iteration._sources', 'fp.iteration._properties'})
        self.assertFalse(reachable(graph, 'iteration._views') & {
            'iteration._selection', 'iteration._selection_views',
            'iteration._selection_plan', 'iteration._queries', 'iteration._masked',
            'iteration._cpu_selection'})
        self.assertIn('iteration._views', graph['iteration._selection_views'])
        self.assertIn('iteration._selection_views', graph['iteration._queries'])
        sources = ROOT / 'src/fp/iteration'
        self.assertIn('struct _ArrayView', (ROOT / 'tests/support/views.mojo').read_text())
        self.assertNotIn('struct _ArrayView', (sources / '_sources.mojo').read_text())
        self.assertNotIn('struct _ArrayView', (sources / '_views.mojo').read_text())
        self.assertIn('def _inspect_ints', profile.read_text())
        self.assertNotIn('def _inspect_ints', (sources / '_properties.mojo').read_text())

    def test_indexed_stage_invocation_does_not_import_pipelines(self):
        graph = dependencies(ROOT)
        for consumer in ('iteration._views', 'functions._stages'):
            self.assertIn('callables._receiver', graph[consumer])
        self.assertFalse([m for m in reachable(graph, 'iteration._views')
                          if m.startswith('functions.')])

    def test_logical_rules_and_plans_do_not_depend_on_storage_or_execution(self):
        graph = dependencies(ROOT)
        forbidden = {'iteration.' + name for name in (
            '_sources', '_views', '_view_facts', '_selection_views', '_queries',
            '_masked', '_cpu_selection', '_indexed_count', '_view_terminals')}
        forbidden.add('_internal.levels')
        for module in ('_properties', '_selection', '_selection_plan', '_count_plan',
                       '_count_policy', '_evaluation'):
            self.assertFalse(reachable(graph, 'iteration.' + module) & forbidden, module)

    def test_optional_backend_dependencies_are_checked_transitively(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            assemble_sources(root / 'src')
            graph = {module_name(p, root, qualified=True):
                     set(module_imports(p, root, qualified=True))
                     for p in (root / 'src').rglob('*.mojo')}
        tuple(TopologicalSorter(graph).static_order())
        self.assertIn('fp.arrays', graph['fp.numax'])
        self.assertIn('numax.core.functional', graph['fp.numax'])
        self.assertIn('numax.core.rowwise', graph['fp.numax'])
        for client in ('_selection', '_ordered', '_scan', '_shapes', '_segments'):
            module = 'fp.numax.' + client
            self.assertIn('fp.numax._placement', graph[module])
            self.assertIn('numax.core.tensor', reachable(graph, module))
        for client in ('_ordered', '_scan'):
            self.assertIn('fp.numax._results', graph['fp.numax.' + client])
        self.assertIn('numax.core', graph['fp.numax._results'])
        self.assertIn('fp.arrays.terminals', graph['fp.numax._scan'])
        self.assertIn('fp._internal.loops', reachable(graph, 'fp.numax._scan'))
        self.assertIn('fp.iteration._views', graph['fp.numax._selection'])
        for module in graph:
            if module.split('.')[:2] != ['fp', 'numax']:
                self.assertFalse({name for name in graph[module]
                                  if name.split('.')[:2] == ['fp', 'numax'] or
                                  name.split('.')[0] in ('fp_gpu', '_fp_gpu', 'fp_numax', 'numax', 'max', 'layout')}, module)
        self.assertNotIn('fp.numax._selection', reachable(graph, 'fp.numax._ordered'))
        self.assertNotIn('fp.numax._ordered', reachable(graph, 'fp.numax._scan'))

    def test_leaf_dependencies_do_not_reach_integration_layers(self):
        graph = dependencies(ROOT)
        for leaf in ('data._result', 'data.control', 'data.non_empty_list', 'data.ior', 'adt.data', 'callables._arguments',
                     'functions.composition', 'callables._identity'):
            reached = reachable(graph, leaf)
            with self.subTest(leaf=leaf):
                self.assertFalse([m for m in reached if
                    m.split('.')[0] in ('algebra', 'effects') or
                    m in ('functions.pipeline', 'data', 'data.result')])
                if leaf == 'data._result':
                    self.assertFalse(reached & {'data._attempt', 'data._capture', 'callables._arguments'})
                if leaf in ('data._result', 'callables._identity'):
                    self.assertFalse([m for m in reached if m.split('.')[0] == 'functions'])
                if leaf == 'callables._arguments':
                    self.assertFalse([m for m in reached if m.split('.')[0] == 'data'])


if __name__ == '__main__':
    unittest.main()
