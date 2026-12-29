"""Comparison evidence is complete, bounded and re-derived from raw artifacts."""
from contextlib import ExitStack, redirect_stdout, redirect_stderr
from copy import deepcopy
from dataclasses import asdict
from io import StringIO
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'scripts'))
import compare_iterators as runner
from fp_tools.cases import CompileCase
from fp_tools.compilation import FocusedCompilation
from fp_tools.iterator_benchmarks import Workload, parse_output, workloads, distribution
from fp_tools.runtime import ROOT, normalized, timed_argv


def paired_output(name='map_dense'):
    lines=[]
    for index in range(9):
        values={'native':(index+10, index*7),'library':(index+20, index*7)}
        for route in (('native','library') if index%2==0 else ('library','native')):
            ns,checksum=values[route]
            lines.append(f'sample {name} {index} {route} {ns} {checksum}')
    return '\n'.join(lines)+f'\nbench {name} native_ns=14 library_ns=24 samples=9\n'


class ObservationTests(unittest.TestCase):
    def test_samples_and_summaries_are_independently_checked(self):
        work=Workload('projection','map_dense');output=paired_output()
        parsed=parse_output(work,output,size=7,repeats=1)
        self.assertEqual(len(parsed['samples']),18)
        changes=[output.replace('0 native 10 0','0 native 10 1'),
                 output.replace('0 native 10 0','0 native -1 0'),
                 output.replace('native_ns=14','native_ns=15'),
                 '\n'.join(output.splitlines()[1:])+'\n',
                 output+output.splitlines()[0]+'\n',
                 output+'unexpected output\n',
                 output.replace('0 native 10 0','0 unknown 10 0')]
        for text in changes:
            with self.subTest(text=text[:60]),self.assertRaises(ValueError):
                parse_output(work,text,size=7,repeats=1)

    def test_property_batches_include_setup_and_all_routes(self):
        lines=['setup 10 20']
        for route,name in enumerate(('native','plain','indexed')):
            lines += [f'batch 32 {route} {route+1}',f'sample count_32 0 {name} {route+1} 8']
        lines+=['properties host: ok']
        output='\n'.join(lines)+'\n'
        self.assertEqual(len(parse_output(Workload('properties','count_32'),output,size=7,repeats=1)['samples']),3)
        with self.assertRaises(ValueError):
            parse_output(Workload('properties','count_32'),output.replace('batch 32 2 3','batch 32 2 4'),size=7,repeats=1)

    def test_collection_capacity_and_allocations_are_not_timings(self):
        parsed=parse_output(Workload('remaining','exact'),'exact 8 8\n'+paired_output('exact'),size=7,repeats=1)
        self.assertEqual(parsed['context']['exact']['capacity'],8)
        with self.assertRaises(ValueError):
            parse_output(Workload('remaining','exact'),'exact 8 7\n'+paired_output('exact'),size=7,repeats=1)
        work=Workload('allocations')
        output=''.join(f'{name} 1 1 32 7\n' for name in work.labels)
        self.assertEqual(len(parse_output(work,output,size=7,repeats=1)['allocations']),11)
        for bad in (output.replace('map_find 1 1 32 7','map_find 1 0 32 7'),
                    output.replace('scan_exact 1 1 32 7','scan_exact 1 1 32 8')):
            with self.assertRaises(ValueError):parse_output(work,bad,size=7,repeats=1)

    def test_inventory_and_process_order_are_deterministic(self):
        selected=workloads(['zip:lists_captured','zip:dense_dense'],['shared','isolated'],True)
        self.assertEqual([w.name for w in selected],['zip-all','zip-lists_captured','zip-dense_dense','allocations-all'])
        order=runner.schedule(['a','b','c'],4,19)
        self.assertEqual(order,runner.schedule(['a','b','c'],4,19))
        for iteration in range(4):self.assertEqual({x['identity'] for x in order if x['round']==iteration},{'a','b','c'})
        for case in ('unknown:a','zip:missing','zip','allocations:map_find'):
            with self.assertRaises(ValueError):workloads([case],['shared'],False)
        self.assertEqual(distribution([8,1,5])['median'],5)
        with self.assertRaises(ValueError):distribution([float('nan')])

    def test_compile_contract_preserves_arguments_and_cpu_target(self):
        case=CompileCase('x.mojo','a'*64,3,extra_includes=('helpers',),target_cpu='broadwell',
                         target_accelerator='nvidia:sm_75',
                         execution_args=('4097','23'),execution_prefix=('taskset','-c','0'))
        self.assertIn('broadwell',case.argv('out'))
        self.assertIn('nvidia:sm_75',case.argv('out'))
        self.assertEqual(case.run_argv('out'),['taskset','-c','0','out','4097','23'])
        self.assertEqual(CompileCase.from_specification(json.loads(json.dumps(asdict(case)))),case)
        for change in ({'execution_args':['7']},{'extra_includes':('bad\0name',)},
                       {'target_cpu':'a b'},{'target_accelerator':'--bad'},{'execution_prefix':(1,)}):
            with self.assertRaises(ValueError):CompileCase('x.mojo','a'*64,3,**change)

    def test_cli_budget_rejection_does_not_reserve_an_output(self):
        for flag,value in [('--threads','3'),('--timeout','181'),('--memory-mib','4097')]:
            with patch.object(sys,'argv',['compare_iterators.py',flag,value]), \
                 patch.object(runner,'run') as run,redirect_stderr(StringIO()):
                with self.assertRaises(SystemExit):runner.main()
                run.assert_not_called()


class BundleTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(dir=ROOT/'.cache')
        self.folder=Path(self.tmp.name)/'run'
        self.lib=Path(self.tmp.name)/'lib';(self.lib/'fp').mkdir(parents=True)
        (self.lib/'fp/__init__.mojo').write_text('fixture library\n')
        self.config=dict(cases=['projection:map_dense'],layouts=['isolated'],
            compilation=asdict(FocusedCompilation()),size=4097,repeats=1,rounds=2,seed=19,
            cpu=0,target_cpu=None,level=3,allocations=False)
        self.calls=[]
        self.fail_build=False

    def tearDown(self):self.tmp.cleanup()

    def command(self,argv,log,*,timeout=180,env=None,timed=False,memory_limit_bytes=None,**kw):
        argv=list(map(str,argv));self.calls.append(argv)
        stdout='';code=0
        if argv[:2]==['mojo','build']:
            if self.fail_build:code=1;stdout='failed fixture compilation\n'
            else:Path(argv[argv.index('-o')+1]).write_bytes(b'fixture executable')
        elif argv[0]=='bash':stdout=paired_output()
        elif argv[0]=='objcopy':Path(argv[-1]).write_bytes(b'fixture text')
        elif argv[0]=='objdump':stdout='fixture disassembly\n'
        log=Path(log);log.parent.mkdir(parents=True,exist_ok=True);log.write_text(stdout)
        return dict(command=timed_argv(argv) if timed else argv,exit_code=code,timeout=False,
                    crashed=False,memory_limit_bytes=memory_limit_bytes,memory_limit_exceeded=False,
                    stdout=stdout,stderr='',seconds=.01,peak_rss_bytes=1024,
                    log=str(log.relative_to(ROOT)))

    def run_fixture(self):
        with ExitStack() as stack:
            stack.enter_context(patch('fp_tools.runs.environment',return_value=dict(compiler=runner.PIN,
                machine='x86_64',platform='Linux fixture',cpu='fixture',target='fixture',pixi='fixture')))
            stack.enter_context(patch.object(runner,'command',side_effect=self.command))
            stack.enter_context(patch('fp_tools.cases.command',side_effect=self.command))
            stack.enter_context(patch('fp_tools.cases.isolated_cache',side_effect=lambda p: ({},p)))
            stack.enter_context(patch.object(runner,'compilers',return_value=[]))
            stack.enter_context(patch.object(runner.os,'sched_getaffinity',return_value={0},create=True))
            stack.enter_context(patch.object(runner.shutil,'which',side_effect=lambda p: None if p=='nvidia-smi' else '/usr/bin/'+p))
            stack.enter_context(redirect_stdout(StringIO()));stack.enter_context(redirect_stderr(StringIO()))
            status=runner.run(SimpleNamespace(output=str(self.folder),library=[('source',str(self.lib))]),self.config)
        return status,json.loads((self.folder/'report.json').read_text())

    def test_complete_bundle_audits_and_rejects_forged_outcomes(self):
        status,report=self.run_fixture()
        self.assertEqual(status,False,report.get('audit_failures') or report.get('failure'))
        self.assertEqual(runner.audit_report(report,self.folder),[])
        self.assertEqual(len(report['measurements']),2)
        variants=[]
        r=deepcopy(report);r['builds']={};variants.append(r)
        r=deepcopy(report);r['measurements'].pop();variants.append(r)
        r=deepcopy(report);r['measurements'][0]['execution']['stdout']='';variants.append(r)
        r=deepcopy(report);r['measurements'][0]['observations']['samples'][0]['ns']=999;variants.append(r)
        r=deepcopy(report);r['summary']={};variants.append(r)
        r=deepcopy(report);r['configuration']['compilation']['memory_mib']=4097;variants.append(r)
        r=deepcopy(report);r['measurements'][0]['compilers_after']=[dict(pid=42,name='mojo')];variants.append(r)
        for r in variants:self.assertTrue(runner.audit_report(r,self.folder))
        (self.lib/'fp/__init__.mojo').write_text('changed\n')
        self.assertTrue(runner.audit_report(report,self.folder))

    def test_failed_build_retains_evidence_and_never_measures(self):
        self.fail_build=True
        status,report=self.run_fixture()
        self.assertTrue(status)
        self.assertFalse(report['passed'])
        self.assertEqual(report['measurements'],[])
        self.assertIn('Build/smoke check failed',report['failure'])
        self.assertFalse(any(a[0]=='bash' for a in self.calls))
        self.assertTrue(runner.audit_report(report,self.folder))


if __name__=='__main__':unittest.main()
