"""Small, serial compilation observations using the shared execution contracts.

Every build uses its own empty Mojo cache: a warm cache hides most of the cost.
Resource observations on Linux do not qualify the historical macOS benchmarks.
Stop at the first failure.
"""
import argparse
from pathlib import Path
import uuid

from fp_tools.cases import rejection_markers
from fp_tools.compilation import FocusedCompilation, observe
from fp_tools.artifacts import library_inputs, library_binding
from fp_tools.runtime import (ROOT, binary_directory, environment, input_changes,
                              inputs, positive_int, reserve_output, write_json)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('sources', nargs='+')
    parser.add_argument('--level', type=int, choices=(0, 3), default=3)
    parser.add_argument('--include', default='src')
    parser.add_argument('--threads', type=positive_int, default=2)
    parser.add_argument('--timeout', type=positive_int, default=180)
    parser.add_argument('--memory-mib', type=positive_int, default=4096)
    parser.add_argument('--output')
    args = parser.parse_args()
    try:
        policy = FocusedCompilation(args.threads, args.timeout, args.memory_mib)
    except ValueError as error:
        parser.error(str(error))
    folder = reserve_output(args.output or f'.cache/compilation/{uuid.uuid4().hex}')
    binaries = binary_directory(folder, 'clients')
    before = inputs()
    library_before = library_inputs(args.include)
    report = dict(host=environment(), records=[], inputs=before, passed=True,
                  library_inputs=library_before)
    for index, source in enumerate(args.sources):
        path = ROOT/source
        rejected = (rejection_markers(path)
                    if path.resolve().parent.name == 'compile_fail' else None)
        case = policy.case(source, args.level, include=args.include, reject=rejected)
        binary = binaries/f'{index}-{Path(source).stem}'
        row = observe(case, binary, folder/f'{index}-{Path(source).stem}', folder)
        failures = row['audit_failures']
        compiled = row['compilation']
        report['records'].append(row)
        print(f'{source} O{args.level}: {compiled["seconds"]:.2f}s cold '
              f'RSS={compiled["peak_rss_bytes"]} passed={row["passed"] and not failures}', flush=True)
        report['input_changes'] = input_changes(before, inputs())
        report.update(library_binding(args.include, library_before))
        report['passed'] &= (row['passed'] and not failures
                             and not report['input_changes'] and not report['library_changes'])
        write_json(folder/'report.json', report)
        if not report['passed']:
            print('; '.join(failures) + '\n' + (compiled['stdout'] + compiled['stderr'])[:6000], flush=True)
            break
    print(folder/'report.json')
    return not report['passed']


if __name__ == '__main__':
    raise SystemExit(main())
