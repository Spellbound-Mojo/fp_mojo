"""Reproduce iterator comparisons on Linux x86-64 without timing pass/fail gates."""
import argparse
from dataclasses import asdict, replace
import json
import os
from pathlib import Path
import random
import shutil
import sys
import uuid

from fp_tools.artifacts import (audit as audit_artifacts, audit_library_binding,
                                library_inputs, manifest)
from fp_tools.cases import audit_case, audit_execution, execute_binary
from fp_tools.compilation import FocusedCompilation, observe
from fp_tools.evidence import digest
from fp_tools.iterator_benchmarks import (DEFAULT_CASES, INCLUDES, SUITES, Workload,
                                          distribution, parse_output, workloads)
from fp_tools.library import precompile
from fp_tools.runs import RunContext, audit_run_paths
from fp_tools.runtime import (ROOT, PIN, accepted, audit_command, command, input_changes,
                              inputs, normalized, positive_int, resolved, sha, write_json)


def experiment_inputs(root=ROOT):
    # Bind imported helpers and the existing allocation interposer as well as
    # entry points. Core/tooling/docs input identity stays with runtime.inputs.
    return {str(p.relative_to(root)): sha(p) for folder in (
        'experiments/iterator-fusion', 'experiments/async-state-machines/tests',
        'experiments/async-state-machines/probes') for p in sorted((root/folder).rglob('*'))
        if p.is_file() and p.suffix in ('.mojo', '.c')}


def compilers(proc=Path('/proc')):
    """Observe competing compiler processes without retaining their arguments."""
    found = []
    for p in proc.iterdir():
        if not p.name.isdecimal():
            continue
        try:
            args = (p/'cmdline').read_bytes().split(b'\0')
        except (FileNotFoundError, ProcessLookupError, PermissionError):
            continue
        name = Path(os.fsdecode(args[0])).name
        if (name == 'mojo' and len(args) > 1 and args[1] in (b'build', b'precompile')
                or name in ('clang', 'clang++', 'gcc', 'g++', 'cc1', 'cc1plus', 'ld.lld')):
            found.append(dict(pid=int(p.name), name=name))
    return sorted(found, key=lambda r: r['pid'])


def launch(cpu, counter=None):
    prefix = ('bash', '-ec', 'ulimit -s 1024; exec "$@"', 'benchmark', 'taskset', '-c', str(cpu))
    return prefix + (('env', 'LD_PRELOAD='+str(counter)) if counter else ())


def case_for(work, library, config, folder):
    policy = FocusedCompilation(**config['compilation'])
    return policy.case(SUITES[work.suite].source, config['level'], include=library,
        extra_includes=INCLUDES, target_cpu=config['target_cpu'], defines=work.defines,
        execution_args=work.args(7, 1), execution_prefix=launch(config['cpu'],
            folder/'alloc_counter.so' if work.suite == 'allocations' else None))


def schedule(identities, rounds, seed):
    rng = random.Random(seed)
    result = []
    for iteration in range(rounds):
        order = list(identities)
        rng.shuffle(order)
        result.extend(dict(round=iteration, identity=name) for name in order)
    return result


def validate_configuration(config):
    policy = FocusedCompilation(**config['compilation'])
    for name in ('rounds','size','repeats','seed','cpu','level'):
        if type(config[name]) is not int:
            raise ValueError('Expected integer configuration: '+name)
    if (config['rounds'] < 1 or config['size'] < 0 or not 1 <= config['repeats'] <= 9
            or config['cpu'] < 0 or config['level'] not in (0,3)):
        raise ValueError('Invalid sample or target configuration')
    workloads(config['cases'],config['layouts'],config['allocations'])
    return policy


def summarize(rows):
    timings, medians, allocations = {}, {}, {}
    for row in rows:
        local = {}
        for sample in row['observations']['samples']:
            key = row['identity'] + '/' + sample['name'] + '/' + sample['route']
            timings.setdefault(key, []).append(sample['ns'])
            local.setdefault(key, []).append(sample['ns'])
        for key, values in local.items():
            medians.setdefault(key, []).append(distribution(values)['median'])
        for sample in row['observations']['allocations']:
            for field in ('allocations', 'frees', 'bytes'):
                key = row['identity'] + '/' + sample['name'] + '/' + field
                allocations.setdefault(key, []).append(sample[field])
    return dict(sample_ns={k: distribution(v) for k,v in sorted(timings.items())},
                process_median_ns={k: distribution(v) for k,v in sorted(medians.items())},
                allocations={k: distribution(v) for k,v in sorted(allocations.items())})


def checked_command(argv, log, *, timeout=60, **options):
    result = command(argv, log, timeout=timeout, **options)
    if not accepted(result) or not audit_command(result):
        raise ValueError('Command failed; see '+str(log))
    return result


def code_commands(binary, prefix):
    return (['objcopy', '-O', 'binary', '--only-section=.text', str(binary), str(prefix)+'.text'],
            ['objdump', '-d', '--no-show-raw-insn', str(binary)])


def generated_code(binary, prefix):
    copy, dump = code_commands(binary, prefix)
    copied = checked_command(copy, prefix.with_suffix('.sections.log'))
    assembly = checked_command(dump, prefix.with_suffix('.assembly.log'))
    record_path = prefix.with_suffix('.assembly.json')
    write_json(record_path,assembly)
    section = Path(str(prefix)+'.text')
    return dict(copy=copied, disassembly=dict(path=str(record_path),sha256=sha(record_path)), text_bytes=section.stat().st_size,
                text_sha256=sha(section), file_bytes=binary.stat().st_size)


def _check_command(record, argv, folder):
    if not accepted(record) or not audit_command(record):
        raise ValueError('Failed command or changed raw log')
    if record['command'] != [normalized(str(x)) for x in argv]:
        raise ValueError('Command differs from the declared comparison')
    if not resolved(record['log']).resolve().is_relative_to(folder):
        raise ValueError('Command log outside bundle')


def audit_report(report, folder):
    """Reconstruct inventory, invocations, observations and summaries from inputs."""
    failures = []
    folder = Path(folder).resolve()
    try:
        binaries = audit_run_paths(report, folder)
        if report['compiler'] != PIN or report['machine'] != 'x86_64' or not report['platform'].startswith('Linux'):
            raise ValueError('Unsupported comparison host/compiler')
        if report['inputs'] != inputs() or report['experiment_inputs'] != experiment_inputs():
            raise ValueError('Changed source or experiment inputs')
        if report['input_changes'] or report['experiment_changes']:
            raise ValueError('Inputs changed during comparison')
        config = report['configuration']
        policy = validate_configuration(config)
        identity = report['source_identity']
        if (identity['input_digest'] != digest(report['inputs'])
                or identity['experiment_digest'] != digest(report['experiment_inputs'])):
            raise ValueError('Source identity digest changed')
        for name,argv in [('head',['git','rev-parse','HEAD']),
                          ('status',['git','status','--porcelain','--untracked-files=all'])]:
            row=identity[name]
            if not audit_command(row) or row['command'] != argv:
                raise ValueError('Source revision observation changed')
        work = workloads(config['cases'], config['layouts'], config['allocations'])
        expected = {label+'-'+w.name: (label,w) for label in report['libraries'] for w in work}
        if set(report['builds']) != set(expected):
            raise ValueError('Incomplete or duplicate compilation inventory')
        for label, library in report['libraries'].items():
            failures += audit_library_binding(library, include=resolved(library['include']),
                expected_inputs=library['library_inputs'])
        if report['package'] is not None:
            built = report['package']
            _check_command(built, ['mojo','precompile','-I','src','--Werror','src/fp',
                                  '-o',folder/'package/fp.mojoc'], folder)
            if built['memory_limit_bytes'] != policy.memory_mib * 1024**2:
                raise ValueError('Package memory policy changed')
        if config['allocations']:
            _check_command(report['counter'], counter_command(folder), folder)
            if report['counter']['memory_limit_bytes'] != policy.memory_mib*1024**2:
                raise ValueError('Counter build memory policy changed')
        for identity, (label,w) in expected.items():
            case = case_for(w, str(resolved(report['libraries'][label]['include'])), config, folder)
            row = report['builds'][identity]
            if normalized(json.dumps(row['specification'],sort_keys=True)) != normalized(json.dumps(asdict(case),sort_keys=True)):
                raise ValueError('Compilation specification changed: '+identity)
            binary = binaries/identity
            failures += audit_case(case,row,binary,folder=folder)
            observations = parse_output(w,row['execution']['stdout'],size=7,repeats=1)
            if row['observations'] != observations:
                raise ValueError('Smoke observations changed')
            copy,dump = code_commands(binary,folder/identity)
            _check_command(row['code']['copy'],copy,folder)
            assembly = resolved(row['code']['disassembly']['path'])
            if not assembly.resolve().is_relative_to(folder) or sha(assembly) != row['code']['disassembly']['sha256']:
                raise ValueError('Disassembly record changed')
            _check_command(json.loads(assembly.read_text()),dump,folder)
            section = folder/(identity+'.text')
            if (row['code']['text_bytes'] != section.stat().st_size
                    or row['code']['text_sha256'] != sha(section)
                    or row['code']['file_bytes'] != binary.stat().st_size):
                raise ValueError('Generated code binding changed')
        ordered = schedule(expected,config['rounds'],config['seed'])
        if report['schedule'] != ordered or len(report['measurements']) != len(ordered):
            raise ValueError('Missing or reordered process samples')
        for row, item in zip(report['measurements'],ordered):
            if row['identity'] != item['identity'] or row['round'] != item['round']:
                raise ValueError('Process order changed')
            label,w = expected[row['identity']]
            case = case_for(w,str(resolved(report['libraries'][label]['include'])),config,folder)
            case = replace(case, execution_args=w.args(config['size'],config['repeats']))
            failures += audit_execution(case,row['execution'],binaries/row['identity'],folder=folder)
            parsed = parse_output(w,row['execution']['stdout'],size=config['size'],repeats=config['repeats'])
            if row['observations'] != parsed or row['compilers_before'] or row['compilers_after']:
                raise ValueError('Invalid observation or competing compilation')
        if report['summary'] != summarize(report['measurements']):
            raise ValueError('Summary disagrees with samples')
        failures += audit_artifacts(report,folder)
    except (KeyError, TypeError, ValueError, OSError, AttributeError, IndexError) as error:
        failures.append(str(error))
    return failures


def counter_command(folder):
    return ['gcc','-O2','-shared','-fPIC','-o',str(folder/'alloc_counter.so'),
            'experiments/async-state-machines/probes/alloc_counter.c','-ldl']


def run(args, config):
    context = RunContext.start(args.output or '.cache/iterator-comparisons/'+uuid.uuid4().hex,'bench')
    folder = context.folder
    experiments = experiment_inputs()
    report = dict(configuration=config, experiment_inputs=experiments, libraries={}, builds={},
                  measurements=[], package=None, counter=None, schedule=[], summary={}, passed=False)
    def save():
        report.update(context.metadata())
        report['experiment_changes'] = input_changes(experiments,experiment_inputs())
        for lib in report['libraries'].values():
            lib['library_changes'] = input_changes(lib['library_inputs'],library_inputs(lib['include']))
        report['artifact_sha256'] = manifest(folder)
        write_json(folder/'report.json',report)
    try:
        if context.host['machine'] != 'x86_64' or not context.host['platform'].startswith('Linux'):
            raise ValueError('This ELF/allocation comparison profile requires Linux x86-64')
        for tool in ('objcopy','objdump','taskset',*(['gcc'] if config['allocations'] else [])):
            if not shutil.which(tool):
                raise ValueError('Missing required tool: '+tool)
        if config['cpu'] not in os.sched_getaffinity(0):
            raise ValueError('Selected CPU is outside the allowed affinity')
        report['hardware'] = dict(memory_bytes=os.sysconf('SC_PAGE_SIZE')*os.sysconf('SC_PHYS_PAGES'),
            allowed_cpus=sorted(os.sched_getaffinity(0)), cpu_details=checked_command(['lscpu'],folder/'cpu.log'))
        if shutil.which('nvidia-smi'):
            report['hardware']['device'] = command(['nvidia-smi'],folder/'device.log',timeout=60)
        else:
            report['hardware']['device'] = None
        report['source_identity'] = dict(input_digest=digest(context.before),experiment_digest=digest(experiments),
            head=command(['git','rev-parse','HEAD'],folder/'git-head.log',timeout=60),
            status=command(['git','status','--porcelain','--untracked-files=all'],folder/'git-status.log',timeout=60))
        policy = FocusedCompilation(**config['compilation'])
        sources = dict(args.library)
        if not sources:
            if compilers(): raise ValueError('Competing compilation before package build')
            package = folder/'package'; package.mkdir()
            report['package'] = precompile(package/'fp.mojoc',folder/'package.log',timeout=policy.timeout,
                                          memory_limit_bytes=policy.memory_mib*1024**2)
            if not accepted(report['package']): raise ValueError('Package compilation failed')
            sources = dict(source='src',package=str(package))
        for label,include in sources.items():
            include = (ROOT/include).resolve()
            if not include.is_relative_to(ROOT): raise ValueError('Libraries must be inside the checkout')
            bound = library_inputs(include)
            if not bound: raise ValueError('Empty library include: '+str(include))
            report['libraries'][label] = dict(include=str(include),library_inputs=bound,library_changes=[])
        if config['allocations']:
            report['counter'] = checked_command(counter_command(folder),folder/'counter.log',
                timeout=policy.timeout,memory_limit_bytes=policy.memory_mib*1024**2)
        inventory = [(label,w) for label in report['libraries']
                     for w in workloads(config['cases'],config['layouts'],config['allocations'])]
        for label,w in inventory:
            identity = label+'-'+w.name
            if compilers(): raise ValueError('Competing compilation before '+identity)
            case = case_for(w,report['libraries'][label]['include'],config,folder)
            binary = context.binaries/identity
            row = observe(case,binary,folder/identity,folder)
            report['builds'][identity] = row
            save()
            if not row['passed'] or row['audit_failures']: raise ValueError('Build/smoke check failed: '+identity)
            row['observations'] = parse_output(w,row['execution']['stdout'],size=7,repeats=1)
            row['code'] = generated_code(binary,folder/identity)
            print('built',identity,flush=True)
            save()
        # All compilation and code extraction finish before any retained timing.
        report['schedule'] = schedule(report['builds'],config['rounds'],config['seed'])
        by_identity = {label+'-'+w.name:(label,w) for label,w in inventory}
        for item in report['schedule']:
            identity = item['identity'];label,w = by_identity[identity]
            before = compilers()
            if before: raise ValueError('Competing compilation before measurement')
            case = case_for(w,report['libraries'][label]['include'],config,folder)
            case = replace(case,execution_args=w.args(config['size'],config['repeats']))
            result = execute_binary(case,context.binaries/identity,folder/(identity+'-round-'+str(item['round'])+'.log'))
            row = dict(**item,execution=result,compilers_before=before,compilers_after=compilers())
            report['measurements'].append(row)
            save()
            errors = audit_execution(case,result,context.binaries/identity,folder=folder)
            if errors or row['compilers_after']: raise ValueError('Measurement execution failed: '+identity)
            row['observations'] = parse_output(w,result['stdout'],size=config['size'],repeats=config['repeats'])
            print('measured',item['round'],identity,flush=True)
            save()
        report['summary'] = summarize(report['measurements'])
        save()
        # The persisted form normalizes paths, exactly as a later audit reads it.
        report['audit_failures'] = audit_report(json.loads((folder/'report.json').read_text()),folder)
        report['passed'] = not report['audit_failures']
        if report['audit_failures']:
            print('; '.join(report['audit_failures']),file=sys.stderr,flush=True)
    except (Exception, KeyboardInterrupt) as error:
        report['failure'] = type(error).__name__+': '+str(error)
        print(report['failure'],file=sys.stderr,flush=True)
    save()
    print('PASS' if report['passed'] else 'FAIL',flush=True)
    print(folder/'report.json',flush=True)
    return not report['passed']


def library_arg(text):
    label, separator, path = text.partition('=')
    if not separator or not label.replace('_','').isalnum() or not path:
        raise argparse.ArgumentTypeError('Libraries use label=directory')
    return label,path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--audit', type=Path, help='Recheck a retained bundle without compiling')
    parser.add_argument('--output')
    parser.add_argument('--case', action='append', dest='cases')
    parser.add_argument('--layout', action='append', choices=('shared','isolated'), dest='layouts')
    parser.add_argument('--library',action='append',type=library_arg,default=[])
    parser.add_argument('--rounds',type=positive_int,default=5)
    parser.add_argument('--size',type=int,default=1<<20)
    parser.add_argument('--repeats',type=int,choices=range(1,10),default=3,help='Property-query samples per process')
    parser.add_argument('--seed',type=int,default=261226)
    parser.add_argument('--cpu',type=int)
    parser.add_argument('--target-cpu')
    parser.add_argument('--level',type=int,choices=(0,3),default=3)
    parser.add_argument('--no-allocations',action='store_true')
    parser.add_argument('--threads',type=positive_int,default=2)
    parser.add_argument('--timeout',type=positive_int,default=180)
    parser.add_argument('--memory-mib',type=positive_int,default=4096)
    args = parser.parse_args()
    if args.audit:
        failures = audit_report(json.loads((args.audit/'report.json').read_text()),args.audit)
        print(json.dumps(dict(passed=not failures,failures=failures),indent=2))
        return bool(failures)
    try:
        policy = FocusedCompilation(args.threads,args.timeout,args.memory_mib)
        if args.size < 0: raise ValueError('Size must be nonnegative')
        if len(dict(args.library)) != len(args.library): raise ValueError('Repeated library label')
        config = dict(cases=args.cases or list(DEFAULT_CASES),layouts=args.layouts or ['shared','isolated'],
            compilation=asdict(policy),size=args.size,repeats=args.repeats,rounds=args.rounds,seed=args.seed,
            cpu=args.cpu if args.cpu is not None else min(os.sched_getaffinity(0)) if hasattr(os,'sched_getaffinity') else 0,
            target_cpu=args.target_cpu,level=args.level,allocations=not args.no_allocations)
        validate_configuration(config)
    except ValueError as error:
        parser.error(str(error))
    return run(args,config)


if __name__ == '__main__':
    raise SystemExit(main())
