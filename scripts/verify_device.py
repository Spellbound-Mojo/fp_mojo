"""Check direct kernel compatibility independently of optional NuMax jobs."""

import argparse
import subprocess
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from fp_tools.cases import CompileCase, audit_case, execute_case, rejection_markers
from fp_tools.artifacts import library_inputs
from fp_tools.library import precompile
from fp_tools.runs import RunContext
from fp_tools.runtime import ROOT, accepted, positive_int, sha, write_json


DIRECT = ('docs/examples/device/run.mojo', 'docs/examples/device/elementwise_kernel.mojo',
          'tests/device/test_flat_matching.mojo',
          'tests/device/test_native_elementwise.mojo', 'tests/device/test_loop_mapping.mojo',
          'tests/device/test_pure_arrays.mojo')
HOST = ('docs/examples/device/host.mojo', 'tests/device/test_expression_host.mojo',
        'tests/device/test_pure_host.mojo', 'tests/device/test_native_host.mojo',
        'experiments/numax/host.mojo')


def inventory():
    for name in DIRECT:
        yield 'direct', name
    for name in HOST:
        yield 'host', name
    yield 'tensor', 'experiments/numax/device.mojo'
    yield 'tensor', 'experiments/numax/resident.mojo'
    yield 'tensor', 'experiments/numax/coordinate_jobs.mojo'
    yield 'tensor', 'experiments/numax/composed_jobs.mojo'
    yield 'tensor', 'experiments/numax/sequence_jobs.mojo'
    yield 'tensor', 'experiments/numax/segment_jobs.mojo'
    yield 'tensor', 'experiments/numax/result_jobs.mojo'
    yield 'tensor', 'experiments/numax/structured_jobs.mojo'
    yield 'tensor', 'experiments/numax/view_jobs.mojo'
    yield 'tensor', 'experiments/numax/composable_jobs.mojo'
    yield 'tensor', 'experiments/numax/column_jobs.mojo'
    yield 'tensor', 'experiments/numax/range_jobs.mojo'
    yield 'tensor', 'experiments/numax/write_jobs.mojo'
    yield 'tensor', 'experiments/numax/resident_answers.mojo'
    yield 'tensor', 'experiments/numax/axis_jobs.mojo'
    for path in sorted((ROOT / 'tests/device/rejections').glob('*.mojo')):
        yield 'rejection', str(path.relative_to(ROOT))


def case_label(group, name, route, level):
    """Keep same-named programs in different client directories distinct."""
    path = Path(name)
    return f'{group}-{path.parent.name}-{path.stem}-{route}-O{level}'


def assemble_sources(destination):
    """Exercise exactly the module tree installed by the Forge recipe."""
    subprocess.run(['bash', 'recipe/assemble.sh', destination], check=True, cwd=ROOT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--group', choices=('all', 'direct', 'host', 'tensor', 'rejection'),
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
    package = run.folder / 'packages'
    package.mkdir()
    # Standalone kernel clients must still build without any tensor modules.
    source = ROOT / 'src'
    if args.group != 'direct':
        source = run.folder / 'source'
        assemble_sources(source)
    sources = library_inputs(source)
    output = package / 'fp.mojoc'
    record = precompile(output, run.folder / 'fp.log', source=source / 'fp',
                        include=source, timeout=600)
    write_json(run.folder / 'fp.json', record)
    if not accepted(record):
        raise SystemExit(f'Precompilation failed for fp in {run.folder}')
    packages = {'fp': sha(output)}

    def check(job):
        group, name, route, level = job
        label = case_label(*job)
        errors = rejection_markers(ROOT / name)
        if bool(errors) != (group == 'rejection'):
            raise ValueError(f'Invalid rejection markers in {name}')
        includes = ('docs/examples/device', 'tests', 'tests/device', 'experiments/numax')
        case = CompileCase.from_source(
            name, level, include=str(source if route == 'source' else package),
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
    unchanged = sha(output) == packages['fp'] and sources == library_inputs(source)
    passed = unchanged and metadata['inputs_unchanged'] and all(row['passed'] for row in rows)
    write_json(run.folder / 'summary.json', dict(**metadata, cases=rows, packages=packages,
                                                packages_unchanged=unchanged, passed=passed))
    print('Device checks', dict(Counter(row['group'] for row in rows)), 'passed', passed)
    if not passed:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
