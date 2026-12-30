"""Check direct kernel compatibility independently of optional GPU adapters."""

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from fp_tools.cases import CompileCase, audit_case, execute_case, rejection_markers
from fp_tools.library import precompile
from fp_tools.runs import RunContext
from fp_tools.runtime import ROOT, accepted, input_changes, positive_int, sha, write_json


DIRECT = ('docs/examples/device/run.mojo', 'tests/device/test_flat_matching.mojo',
          'tests/device/test_native_elementwise.mojo')
HOST = ('docs/examples/device/host.mojo', 'tests/device/test_row_storage.mojo',
        'tests/device/test_value_codec.mojo', 'tests/device/test_expression_host.mojo',
        'tests/device/test_pure_host.mojo', 'tests/device/test_native_host.mojo')


def inventory():
    for name in DIRECT:
        yield 'direct', name
    for name in HOST:
        yield 'host', name
    for path in sorted((ROOT / 'tests/device').glob('test_*.mojo')):
        name = str(path.relative_to(ROOT))
        if name not in DIRECT + HOST:
            yield 'adapter', name
    for path in sorted((ROOT / 'tests/device/rejections').glob('*.mojo')):
        yield 'rejection', str(path.relative_to(ROOT))


def graph_inputs():
    # The alias rejection imports the native graph client. Experiments are
    # outside the ordinary library snapshot taken by RunContext.
    return {str(path.relative_to(ROOT)): sha(path)
            for path in (ROOT / 'experiments/max-graph').rglob('*.mojo')}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--group', choices=('all', 'direct', 'host', 'adapter', 'rejection'),
                        default='all')
    parser.add_argument('--jobs', type=positive_int, default=1)
    parser.add_argument('--target-accelerator', help='explicit Mojo target for compile-only rejections')
    args = parser.parse_args()
    if args.target_accelerator is not None and args.group != 'rejection':
        parser.error('cross-target diagnostics require --group rejection')
    clients = [(group, name) for group, name in inventory() if args.group in ('all', group)]
    if not clients:
        parser.error('empty device test group')
    run = RunContext.start(args.output, 'device')
    check_graph = any(group == 'rejection' for group, _ in clients)
    support = graph_inputs() if check_graph else {}
    package = run.folder / 'packages'
    package.mkdir()
    packages = {}
    # The direct matrix deliberately has no precompiled adapter available.
    for name in (('fp',) if args.group == 'direct' else ('fp', '_fp_gpu', 'fp_gpu')):
        output = package / (name + '.mojoc')
        record = precompile(output, run.folder / (name + '.log'), source='src/' + name,
                            include='src' if name == 'fp' else str(package), timeout=600)
        write_json(run.folder / (name + '.json'), record)
        if not accepted(record):
            raise SystemExit(f'Precompilation failed for {name} in {run.folder}')
        packages[name] = sha(output)

    def check(job):
        group, name, route, level = job
        label = f'{group}-{Path(name).stem}-{route}-O{level}'
        errors = rejection_markers(ROOT / name)
        if bool(errors) != (group == 'rejection'):
            raise ValueError(f'Invalid rejection markers in {name}')
        includes = ('docs/examples/device', 'tests', 'tests/device')
        if group == 'rejection':
            includes += ('experiments/max-graph',)
        case = CompileCase.from_source(
            name, level, include='src' if route == 'source' else str(package),
            extra_includes=includes, reject=errors or None, compiler_threads=2,
            target_accelerator=args.target_accelerator, compile_timeout=600, execution_timeout=120)
        binary = run.binaries / label
        result = execute_case(case, binary, run.folder / label)
        issues = audit_case(case, result, binary, folder=run.folder)
        passed = result['passed'] and not issues
        write_json(run.folder / (label + '.json'), dict(source=name, issues=issues, **result))
        print('PASS' if passed else 'FAIL', label, flush=True)
        return dict(group=group, name=name, route=route, level=level, passed=passed)

    jobs = [(group, name, route, level) for route in ('source', 'package')
            for level in (0, 3) for group, name in clients]
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        rows = list(pool.map(check, jobs))
    metadata = run.metadata()
    metadata['target_accelerator'] = args.target_accelerator
    unchanged = all(sha(package / (name + '.mojoc')) == digest
                    for name, digest in packages.items())
    changes = input_changes(support, graph_inputs()) if check_graph else []
    passed = unchanged and not changes and metadata['inputs_unchanged'] and all(row['passed'] for row in rows)
    write_json(run.folder / 'summary.json', dict(**metadata, cases=rows, packages=packages,
                                                graph_inputs=support, graph_changes=changes,
                                                packages_unchanged=unchanged, passed=passed))
    print('Device checks', dict(Counter(row['group'] for row in rows)), 'passed', passed)
    if not passed:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
