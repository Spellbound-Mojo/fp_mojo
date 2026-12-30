"""The import DAG and leaf boundaries are part of the architecture contract."""
import re
import sys
import unittest
from graphlib import TopologicalSorter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
from module_layout import declared_imports, module_imports, module_name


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
    def test_native_packages_exclude_python_and_experiments(self):
        for package in ('fp', 'fp_gpu', '_fp_gpu', 'fp_numax'):
            for path in (ROOT / 'src' / package).rglob('*.mojo'):
                for name in declared_imports(path):
                    parts = name.split('.')
                    self.assertFalse({'python', 'experiments', 'support', 'tests'} & set(parts), (path, name))
                    self.assertFalse(parts[0].startswith('test_'), (path, name))
                    if 'numax' in parts:
                        self.assertEqual(package, 'fp_numax', (path, name))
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
        folders = ('fp/arrays', 'fp/iteration', 'fp_gpu', '_fp_gpu', 'fp_numax')
        files = [p for folder in folders for p in (ROOT / 'src' / folder).rglob('*.mojo')]
        files.append(ROOT / 'experiments/max-graph/managed.mojo')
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

    def test_calibration_is_independent_of_physical_execution(self):
        graph = dependencies(ROOT)
        self.assertIn('arrays._calibration', graph['arrays._execution'])
        self.assertFalse(graph['arrays._calibration'])
        timer = '_internal.measurement'
        self.assertFalse(graph[timer])
        self.assertEqual({owner for owner, deps in graph.items() if timer in deps},
                         {'arrays._execution'})
        for owner in ('arrays._plan', 'arrays._actions', 'iteration._placement'):
            self.assertFalse({'arrays._calibration', timer} & reachable(graph, owner))
        # Inspection can consume supplied measurements, never time a job.
        for path in (ROOT / 'src/fp/arrays').glob('*.mojo'):
            self.assertNotIn('std.time', declared_imports(path), path)
        for package in ('fp_gpu', '_fp_gpu'):
            for path in (ROOT / 'src' / package).rglob('*.mojo'):
                self.assertNotIn('fp.arrays._calibration', declared_imports(path), path)
                self.assertNotIn('._estimate(', path.read_text(), path)

    def test_gpu_adapters_use_public_max_interfaces(self):
        for package in ('fp_gpu', '_fp_gpu'):
            for path in (ROOT / 'src' / package).rglob('*.mojo'):
                for name in declared_imports(path):
                    parts = name.split('.')
                    if parts[0] in {'max', 'layout', 'algorithm', 'nn'}:
                        self.assertFalse(any(p.startswith('_') for p in parts), (path, name))
                    if package == 'fp_gpu':
                        self.assertFalse(name.startswith('max.gpu.primitives'), path)
                if package == 'fp_gpu':
                    self.assertNotIn('.enqueue_function[', path.read_text(), path)

    def test_physical_launch_owners_are_explicit(self):
        backend = ROOT / 'src/_fp_gpu'
        owners = {p.stem for p in backend.rglob('*.mojo')
                  if '.enqueue_function[' in p.read_text()}
        self.assertEqual(owners, {'_materialize', '_indexed_reduction', '_prefix', '_scan'})
        for name in ('_selection_plan', '_evaluation'):
            module = ROOT / 'src/fp/iteration' / (name + '.mojo')
            self.assertNotIn('WARP_SIZE', module.read_text())
            self.assertNotIn('grid_dim', module.read_text())

    def test_traversals_share_pinned_storage_below_matching(self):
        graph = dependencies(ROOT)
        for user in ('adt.algorithms', 'adt.graph', 'matching._engine'):
            self.assertIn('adt._stack', graph[user])
        self.assertFalse(any(m.startswith('matching.') for m in reachable(graph, 'adt._stack')))

    def test_all_modules_form_a_dag(self):
        graph = dependencies(ROOT)
        self.assertGreater(len(graph), 50)
        tuple(TopologicalSorter(graph).static_order())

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
                    '_indexed_count', '_selection_count', '_exact_addition')}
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

    def test_exact_addition_policy_is_shared_and_independent_of_execution(self):
        graph = dependencies(ROOT)
        policy = 'iteration._exact_addition'
        self.assertNotIn(policy, reachable(graph, 'iteration._selection'))
        self.assertIn(policy, graph['iteration._masked'])
        self.assertIn(policy, graph['iteration._selection_plan'])
        self.assertFalse(reachable(graph, policy) & {
            'iteration._queries', 'iteration._selection_plan',
            'iteration._sources', 'iteration._views', 'iteration._masked',
            'iteration._cpu_selection'})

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
        self.assertIn('iteration._packs', graph['iteration._rank'])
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

    def test_device_backend_is_optional_and_independent_of_benchmarks(self):
        graph = dependencies(ROOT)
        for path in (ROOT / 'src/fp').rglob('*.mojo'):
            imports = {name.split('.')[0] for name in declared_imports(path)}
            self.assertFalse(imports & {'max', 'layout', 'builtin_kernels', '_fp_gpu'}, path)

        device = ROOT / 'src/_fp_gpu'
        self.assertTrue((device / 'selection.mojo').is_file())
        self.assertIn('fp.iteration._selection_plan', declared_imports(device / 'selection.mojo'))
        for path in device.rglob('*.mojo'):
            for name in declared_imports(path):
                if name.startswith('.'):
                    continue
                if name == 'nn.slice':
                    self.assertEqual(path.name, '_binding.mojo')
                    continue
                if name in {'algorithm', 'builtin_kernels.monoids'}:
                    self.assertEqual(path.name, '_native_reduction.mojo')
                    continue
                self.assertIn(name.split('.')[0], {'std', 'fp', 'layout', 'max', '_fp_gpu'},
                              f'{path} imports {name}')
                self.assertNotEqual(name, 'std.testing', path)
                if name.startswith('fp.'):
                    reached = reachable(graph, name[3:])
                    self.assertNotIn('iteration._masked', reached, path)
                    self.assertNotIn('iteration._queries', reached, path)

    def test_parallel_algebra_and_device_transport_have_separate_owners(self):
        graph = dependencies(ROOT)
        witness = 'algebra._parallel'
        self.assertEqual(graph[witness], {'algebra.protocols'})
        self.assertEqual(declared_imports(ROOT / 'tests/support/parallel.mojo'),
                         {'fp.algebra._parallel', 'fp.algebra.monoids', 'fp.algebra.protocols'})
        self.assertNotIn(witness, reachable(graph, 'iteration._exact_addition'))
        backend = ROOT / 'src/_fp_gpu/_reduction.mojo'
        imports = declared_imports(backend)
        self.assertIn('fp.algebra._parallel', imports)
        self.assertNotIn('fp.algebra._parallel_product', imports)
        self.assertIn('support.parallel',
                      declared_imports(ROOT / 'tests/support/codecs.mojo'))
        self.assertFalse([name for name in imports if name.startswith('fp.iteration.')])
        # Native adapters share the row executor, which delegates lane merging.
        self.assertIn('_ordered_reduce[',
                      (ROOT / 'src/_fp_gpu/_indexed_reduction.mojo').read_text())
        self.assertIn('_enqueue_reduction_levels[',
                      (ROOT / 'src/_fp_gpu/selection.mojo').read_text())
        self.assertIn('_enqueue_reduction[',
                      (ROOT / 'experiments/iterator-fusion/consumers_gpu.mojo').read_text())
        self.assertNotIn('warp.shuffle_down',
                         (ROOT / 'experiments/iterator-fusion/consumers_gpu.mojo').read_text())

    def test_device_source_binding_and_reduction_do_not_depend_on_selection(self):
        backend = ROOT / 'src/_fp_gpu'
        for name in ('_binding.mojo', '_indexed_reduction.mojo'):
            imports = declared_imports(backend / name)
            self.assertFalse([m for m in imports if 'selection' in m or 'queries' in m])
        self.assertIn('fp.iteration._sources', declared_imports(backend / '_binding.mojo'))
        imports = declared_imports(backend / '_indexed_reduction.mojo')
        self.assertIn('._schedule', imports)
        self.assertIn('._binding', imports)
        self.assertIn('._reduction', imports)

    def test_prefix_clients_can_sum_without_selection(self):
        for name in ('tests/device/test_record_fields.mojo',
                     'experiments/iterator-fusion/submission_gpu.mojo'):
            imports = declared_imports(ROOT / name)
            self.assertIn('_fp_gpu._reduction', imports, name)
            self.assertNotIn('_fp_gpu.selection', imports, name)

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
                       '_count_policy', '_exact_addition', '_evaluation'):
            self.assertFalse(reachable(graph, 'iteration.' + module) & forbidden, module)

    def test_optional_backend_dependencies_are_checked_transitively(self):
        graph = {module_name(p, ROOT, qualified=True):
                 set(module_imports(p, ROOT, qualified=True))
                 for p in (ROOT / 'src').rglob('*.mojo')}
        tuple(TopologicalSorter(graph).static_order())
        forbidden = {'fp.iteration.' + name for name in (
            '_queries', '_masked', '_cpu_selection', '_cpu_lanes')}
        self.assertIn('fp_gpu.arrays', graph['fp_gpu'])
        self.assertIn('fp_gpu._expression', graph['fp_gpu'])
        self.assertIn('fp_gpu.batching', graph['fp_gpu'])
        self.assertIn('_fp_gpu._batch', graph['fp_gpu.batching'])
        self.assertNotIn('_fp_gpu._scan', reachable(graph, 'fp_gpu.batching'))
        self.assertIn('fp_gpu.algebra', graph['fp_gpu'])
        for executor in ('_fp_gpu._scan', '_fp_gpu._prefix', '_fp_gpu._indexed_reduction'):
            self.assertIn(executor, graph['fp_gpu.algebra'])
        self.assertIn('_fp_gpu._rows', graph['_fp_gpu._materialize'])
        self.assertIn('_fp_gpu._value_codec', graph['_fp_gpu._materialize'])
        self.assertIn('_fp_gpu._materialize', graph['fp_gpu.arrays'])
        self.assertIn('_fp_gpu.selection', graph['fp_gpu.arrays'])
        self.assertIn('_fp_gpu._batch', graph['fp_gpu._expression'])
        self.assertIn('_fp_gpu._materialize', graph['fp_gpu._expression'])
        self.assertNotIn('fp.arrays.indexed', reachable(graph, 'fp_gpu._expression'))
        # Only the synchronous dispatcher can call the host array
        # entry points. Check every other edge, including indirect imports
        # from the dispatcher, against the physical executor boundary.
        host = {'fp.arrays.indexed', 'fp.arrays._execution', 'fp.arrays._actions'}
        dispatcher = 'fp_gpu.placement'
        self.assertIn(dispatcher, graph['fp_gpu'])
        self.assertTrue(host <= graph[dispatcher])
        device_edges = dict(graph)
        device_edges[dispatcher] = graph[dispatcher] - host
        for module in sorted(name for name in graph if name.startswith(('fp_gpu.', '_fp_gpu.'))):
            reached = reachable(graph, module)
            self.assertFalse(reachable(device_edges, module) & (forbidden | host), module)
            if module != dispatcher:
                self.assertNotIn(dispatcher, reached)
            self.assertFalse([name for name in reached if name.startswith(('bench_', 'indexed_'))])
        for module in (name for name in graph if name.startswith('fp.')):
            self.assertFalse([name for name in graph[module] if
                              name.split('.')[0] in ('fp_gpu', '_fp_gpu', 'max', 'layout')], module)
        for module in sorted(name for name in graph if name.startswith('_fp_gpu.') and name != '_fp_gpu.selection'):
            self.assertFalse(reachable(graph, module) & {
                '_fp_gpu.selection', 'fp.iteration._selection', 'fp.iteration._selection_plan',
                'fp.iteration._selection_views'})
        # These are real qualified edges, not disconnected graphs that pass
        # solely because names from the two packages never meet.
        self.assertNotIn('fp.iteration._warp_plan', graph)
        self.assertIn('fp._internal.levels', graph['_fp_gpu._schedule'])
        self.assertEqual({m for m in graph['_fp_gpu._schedule'] if not m.startswith('max.')},
                         {'fp._internal.levels'})
        for client in ('_fp_gpu.selection', '_fp_gpu._prefix', '_fp_gpu._indexed_reduction'):
            self.assertIn('_fp_gpu._schedule', graph[client])
        self.assertIn('_fp_gpu._prefix', graph['_fp_gpu.selection'])
        self.assertNotIn('_fp_gpu._indexed_reduction', reachable(graph, '_fp_gpu._prefix'))
        self.assertNotIn('_fp_gpu._prefix', reachable(graph, '_fp_gpu._indexed_reduction'))
        self.assertIn('_fp_gpu._rows', graph['_fp_gpu._scan'])
        self.assertIn('fp._internal.loops', graph['_fp_gpu._scan'])
        self.assertFalse(reachable(graph, '_fp_gpu._scan') & {
            '_fp_gpu._prefix', '_fp_gpu._indexed_reduction', '_fp_gpu._reduction'})
        for executor in ('_fp_gpu._prefix', '_fp_gpu._indexed_reduction'):
            self.assertIn('_fp_gpu._rows', graph[executor])
        self.assertFalse(reachable(graph, '_fp_gpu._rows') & {
            '_fp_gpu._prefix', '_fp_gpu._indexed_reduction', '_fp_gpu._reduction',
            '_fp_gpu.selection'})
        self.assertIn('_fp_gpu._binding', graph['_fp_gpu._indexed_reduction'])
        self.assertEqual({m for m in graph['_fp_gpu._batch'] if not m.startswith('std.')},
                         {'_fp_gpu._binding', 'fp.iteration._views',
                          'fp.iteration._sources', 'layout.layout'})
        self.assertIn('_fp_gpu._batch', declared_imports(ROOT / 'tests/device/test_record_fields.mojo'))
        self.assertFalse(reachable(graph, '_fp_gpu._batch') & {
            '_fp_gpu._prefix', '_fp_gpu._indexed_reduction', '_fp_gpu._materialize'})
        self.assertIn('fp.iteration._sources', graph['_fp_gpu._binding'])
        self.assertIn('fp.iteration._views', graph['_fp_gpu._binding'])
        self.assertNotIn('fp.iteration._views', graph['_fp_gpu.selection'])
        self.assertNotIn('fp.iteration._lanes', reachable(graph, '_fp_gpu._binding'))

    def test_reduction_permissions_are_independent_of_collectives(self):
        graph = {module_name(p, ROOT, qualified=True):
                 set(module_imports(p, ROOT, qualified=True))
                 for p in (ROOT / 'src').rglob('*.mojo')}
        reached = reachable(graph, '_fp_gpu._reduction')
        self.assertNotIn('_fp_gpu._collectives', reached)
        self.assertFalse([name for name in reached if name.startswith('max.gpu')])
        self.assertIn('_fp_gpu._reduction', graph['_fp_gpu._collectives'])

    def test_value_encodings_are_independent_of_execution_algebra(self):
        graph = {module_name(p, ROOT, qualified=True):
                 set(module_imports(p, ROOT, qualified=True))
                 for p in (ROOT / 'src').rglob('*.mojo')}
        for module in ('_fp_gpu._value_codec', '_fp_gpu._tagged'):
            reached = reachable(graph, module)
            self.assertFalse([name for name in reached if
                              name.startswith(('fp.algebra.', '_fp_gpu._reduction',
                                               '_fp_gpu._prefix', '_fp_gpu._indexed_reduction'))])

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
