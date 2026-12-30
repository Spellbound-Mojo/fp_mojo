"""Maintained benchmark inventory and validation of native measurement output."""
from dataclasses import dataclass
import math
import re


@dataclass(frozen=True)
class Suite:
    source: str
    labels: tuple[str, ...]
    kind: str = 'paired'
    selector: str = 'FP_BENCH_CASE'
    defines: tuple[str, ...] = ()


SUITES = {
    'projection': Suite('experiments/iterator-fusion/bench_projection.mojo', (
        'map_dense', 'indexed_dense', 'map_even', 'indexed_even', 'map_sparse', 'indexed_sparse')),
    'zip': Suite('experiments/iterator-fusion/bench_zip.mojo', (
        'plain', 'always', 'left_only', 'right_only', 'dense_dense', 'half_half', 'sparse_sparse',
        'dense_sparse', 'sparse_dense', 'short_left', 'short_right', 'captured', 'lists',
        'lists_reversed', 'scrambled', 'lists_captured'), 'zip', 'FP_ZIP_CASE'),
    'stateful': Suite('experiments/iterator-fusion/bench_stateful.mojo', (
        'take_while', 'drop_while', 'scan_left', 'scan_map', 'window', 'take_pulls', 'drop_pulls',
        'snapshot_pulls', 'output_pulls', 'snapshot_free', 'output_free',
        'shifted_snapshot_pulls', 'shifted_output_pulls', 'snapshot_first', 'snapshot_each',
        'output_each', 'output_search', 'unfiltered_pulls', 'sparse_pulls', 'sparse_search',
        'sparse_sum'), defines=('FP_SHARED_SCANS=1', 'FP_SCAN_CONTROLS=1')),
    'remaining': Suite('experiments/iterator-fusion/bench_remaining.mojo',
                       ('exact', 'unknown'), selector='FP_REMAINING_CASE'),
    'properties': Suite('experiments/iterator-fusion/bench_properties.mojo',
                       ('count_1', 'count_32'), 'properties', 'FP_PROPERTIES_QUERIES'),
    'fusion': Suite('experiments/iterator-fusion/bench_fusion_client.mojo', (
        'map_sum', 'sum_by', 'dense_filter_map_sum', 'sparse_filter_map_sum', 'two_filters_map_sum',
        'filter_map_sum', 'flat_map_sum', 'filtered_zip_sum', 'map_find', 'map_collect',
        'array_map', 'array_sum_by', 'array_find', 'list_map')),
    'allocations': Suite('experiments/iterator-fusion/allocations.mojo', (
        'map_find_direct', 'map_find', 'filtered_zip_sum_direct', 'filtered_zip_sum',
        'array_map_direct', 'array_map', 'map_collect_direct', 'map_collect',
        'scan_direct', 'scan_exact', 'scan_unknown'), 'allocations'),
}
DEFAULT_CASES = ('projection:map_dense', 'zip:lists_captured', 'stateful:snapshot_pulls',
                 'remaining:exact', 'properties:count_32', 'fusion:map_collect',
                 'fusion:filtered_zip_sum')
INCLUDES = ('tests', 'tests/benchmarks', 'experiments/iterator-fusion', 'experiments/async-state-machines/tests')
ZIP_ROUTES = ('native', 'pulls', 'zip', 'zip_with', 'sum')


@dataclass(frozen=True)
class Workload:
    suite: str
    selection: str = 'all'

    @property
    def name(self):
        return self.suite + '-' + self.selection

    @property
    def labels(self):
        return SUITES[self.suite].labels if self.selection == 'all' else (self.selection,)

    @property
    def defines(self):
        suite = SUITES[self.suite]
        choice = self.selection
        if suite.kind == 'properties':
            choice = '0' if choice == 'all' else choice.removeprefix('count_')
        return ('FP_BENCH_RAW=1', *suite.defines, suite.selector + '=' + choice)

    def args(self, size, repeats):
        if self.suite == 'allocations':
            return ()
        if self.suite == 'properties':
            return (str(repeats),)
        if self.suite == 'zip':
            return (str(size), '23')
        return (str(size),)


def workloads(cases, layouts, allocations):
    if not layouts or any(layout not in ('shared','isolated') for layout in layouts):
        raise ValueError('Layouts must select shared or isolated compilation')
    if not cases or type(allocations) is not bool:
        raise ValueError('A comparison needs cases and an explicit allocation policy')
    result = []
    for case in cases:
        if ':' not in case:
            raise ValueError('Cases use suite:workload, for example zip:lists_captured')
        suite, name = case.split(':', 1)
        if suite not in SUITES or suite == 'allocations' or name not in SUITES[suite].labels:
            raise ValueError('Unknown benchmark case: ' + case)
        for layout in layouts:
            item = Workload(suite, 'all' if layout == 'shared' else name)
            if item not in result:
                result.append(item)
    if allocations:
        result.append(Workload('allocations'))
    return result


def observation_order(work, repeats):
    kind = SUITES[work.suite].kind
    if kind == 'properties':
        return [(name, i, ('native', 'plain', 'indexed')[(i+j) % 3])
                for i in range(repeats) for name in work.labels for j in range(3)]
    count = 10 if kind == 'zip' else 9
    return [(name, i, route) for name in work.labels for i in range(count)
            for route in (ZIP_ROUTES[i % 5:] + ZIP_ROUTES[:i % 5] if kind == 'zip'
                          else (('library', 'native') if i % 2 else ('native', 'library')))]


def upper_median(values):
    return sorted(values)[len(values)//2]


def parse_output(work, stdout, *, size, repeats):
    """Reject incomplete/duplicate samples and independently check paired results."""
    samples, summaries, contexts, batches = [], {}, {}, []
    kind = SUITES[work.suite].kind
    if kind == 'allocations':
        records = []
        for line in stdout.splitlines():
            name, allocations, frees, requested, checksum = line.split()
            row = dict(name=name, allocations=int(allocations), frees=int(frees),
                       bytes=int(requested), checksum=int(checksum))
            if min(row[k] for k in ('allocations', 'frees', 'bytes')) < 0 or row['allocations'] != row['frees']:
                raise ValueError('Unbalanced or invalid allocation observation')
            records.append(row)
        if [r['name'] for r in records] != list(work.labels) or not any(r['allocations'] for r in records):
            raise ValueError('Missing or reordered allocation observations')
        by_name = {r['name']: r for r in records}
        for name in work.labels:
            reference = name + '_direct' if name + '_direct' in by_name else 'scan_direct'
            if name.endswith('_direct'):
                continue
            if by_name[name]['checksum'] != by_name[reference]['checksum']:
                raise ValueError('Allocation workload checksum mismatch')
        return dict(samples=[], allocations=records, context={})
    seen_header = False
    for line in stdout.splitlines():
        parts = line.split()
        if parts and parts[0] == 'sample' and len(parts) == 6:
            _, name, index, route, ns, checksum = parts
            row = dict(name=name, index=int(index), route=route, ns=int(ns), checksum=int(checksum))
            if row['ns'] < 0:
                raise ValueError('Negative duration')
            samples.append(row)
        elif line.startswith('bench '):
            match = re.fullmatch(r'bench (\w+) native_ns=(\d+) library_ns=(\d+) samples=9', line)
            if not match or match[1] in summaries:
                raise ValueError('Invalid or duplicate paired summary')
            summaries[match[1]] = dict(native=int(match[2]), library=int(match[3]))
        elif kind == 'zip' and line == 'case direct_ns pulls_ns zip_ns zip_with_ns sum_ns' and not seen_header:
            seen_header = True
        elif kind == 'zip' and len(parts) == 6 and parts[0] in work.labels:
            if parts[0] in summaries:
                raise ValueError('Duplicate zip summary')
            summaries[parts[0]] = dict(zip(ZIP_ROUTES, map(int, parts[1:])))
        elif work.suite == 'remaining' and len(parts) == 3 and parts[0] in work.labels:
            length, capacity = map(int, parts[1:])
            if parts[0] in contexts or length != size+1 or capacity < length:
                raise ValueError('Invalid collection length/capacity')
            contexts[parts[0]] = dict(length=length, capacity=capacity)
        elif kind == 'properties' and parts and parts[0] == 'setup' and len(parts) == 3:
            times = list(map(int, parts[1:]))
            if min(times) < 0:
                raise ValueError('Invalid setup duration')
            contexts.setdefault('setup_ns', []).append(times)
        elif kind == 'properties' and parts and parts[0] == 'batch' and len(parts) == 4:
            batches.append(tuple(map(int, parts[1:])))
        elif kind == 'properties' and line == 'properties host: ok' and not seen_header:
            seen_header = True
        else:
            raise ValueError('Unrecognized benchmark output: ' + line)
    keys = [(r['name'], r['index'], r['route']) for r in samples]
    if keys != observation_order(work, repeats):
        raise ValueError('Missing, duplicate or reordered raw samples')
    checksums = {}
    for row in samples:
        key = row['name'], row['index']
        if checksums.setdefault(key, row['checksum']) != row['checksum']:
            raise ValueError('Paired checksum mismatch')
    if kind == 'properties':
        expected = [(int(r['name'].removeprefix('count_')), ('native','plain','indexed').index(r['route']), r['ns']) for r in samples]
        if not seen_header or len(contexts.get('setup_ns', [])) != repeats or batches != expected:
            raise ValueError('Incomplete property observations')
    else:
        if set(summaries) != set(work.labels) or (kind == 'zip' and not seen_header):
            raise ValueError('Missing benchmark summaries')
        for name, routes in summaries.items():
            for route, ns in routes.items():
                values = [r['ns'] for r in samples if r['name'] == name and r['route'] == route]
                if ns != upper_median(values):
                    raise ValueError('Summary disagrees with raw samples')
        if work.suite == 'remaining' and set(contexts) != set(work.labels):
            raise ValueError('Missing collection observations')
    return dict(samples=samples, allocations=[], context=contexts)


def distribution(values):
    """Descriptive observations, without a performance pass/fail threshold."""
    values = sorted(values)
    if not values or any(not math.isfinite(v) for v in values):
        raise ValueError('Expected finite observations')
    def percentile(fraction):
        position = fraction*(len(values)-1)
        low = int(position)
        high = min(low+1,len(values)-1)
        return values[low]+(values[high]-values[low])*(position-low)
    return dict(count=len(values), minimum=values[0], median=upper_median(values),
                p10=percentile(.1), p90=percentile(.9), maximum=values[-1])
