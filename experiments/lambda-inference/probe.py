"""Measure public lambda forms without making current inference limits a contract."""

import argparse
import sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, replace
from pathlib import Path

from clients import clients

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "scripts"))

from fp_tools.artifacts import library_binding, library_inputs
from fp_tools.cases import CompileCase, audit_case, execute_case
from fp_tools.library import precompile
from fp_tools.runs import RunContext
from fp_tools.runtime import ROOT, _DIAGNOSTIC, accepted, audit_command, positive_int, sha, write_json


def experiment_inputs():
    return {p.name: sha(p) for p in (HERE / "clients.py", HERE / "probe.py")}


def observation(case, name, record):
    """Classify known compiler responses separately from failed controls and bad output."""
    if name.endswith(("-full", "-control")) or record["execution"] is not None:
        return case, "runs"
    markers = []
    status = "rejected"
    for match in _DIAGNOSTIC.finditer(record["compilation"]["stderr"]):
        _, line, kind, message = match.groups()
        if kind != "error":
            continue
        if message == "TODO: function type conversions between closures not supported yet":
            status = "conversion"
        elif message.startswith("ambiguous call"):
            status = "ambiguous"
        elif not message.startswith(("no matching method", "no matching function", "invalid call",
                                     "cannot form a reference to overloaded declaration",
                                     "cannot implicitly convert 'Int' value to 'None'")):
            # A failed raising call can also erase the inferred error in its handler.
            if not (markers and name.startswith("raising-") and message == "'Error' value has no attribute 'n'"):
                return case, "failed"
        markers.append(f"@{line} {message}")
    if not markers:
        return case, "failed"
    # Reuse the runner's raw-log, crash, location and execution checks. These
    # observations describe this build only. Future compilers may accept them.
    return replace(case, reject=tuple(markers), stdout_sha256=None), status


def check(run, task):
    name, case, route = task
    label = f"{name}-{route}-O{case.optimization}"
    binary = run.binaries / label
    record = execute_case(case, binary, run.folder / "logs" / label)
    observed, status = observation(case, name, record)
    failures = audit_case(observed, record, binary, folder=run.folder)
    if failures or (status == "runs") != record["passed"]:
        status = "failed"
    print(label, status, flush=True)
    return dict(name=name, route=route, specification=asdict(case), status=status,
                audit_failures=failures, **record)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True)
    parser.add_argument("--jobs", type=positive_int, default=4)
    args = parser.parse_args()
    if Path.cwd().resolve() != ROOT:
        parser.error("Run from the repository root")
    run = RunContext.start(args.output, "inference")
    before = experiment_inputs()
    source = run.folder / "clients"
    package = run.folder / "package"
    source.mkdir()
    package.mkdir()
    (run.folder / "logs").mkdir()
    build = precompile(package / "fp.mojoc", run.folder / "package.log")
    if not accepted(build) or not audit_command(build):
        raise SystemExit("Library build failed. Inspect package.log.")
    inputs = library_inputs(package)
    tasks = []
    for name, expected, program in clients():
        path = source / (name + ".mojo")
        with path.open("x") as f:
            f.write(program)
        for route, include in (("source", "src"), ("package", str(package))):
            for level in (0, 3):
                case = CompileCase.from_source(str(path.relative_to(ROOT)), level, include=include,
                                               expected_stdout=expected, werror=True, compiler_threads=2)
                tasks.append((name, case, route))
    print(f"{len(tasks)} checks", flush=True)
    with ThreadPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(lambda task: check(run, task), tasks))
    matrix = {}
    for row in rows:
        key = f"{row['route']}-O{row['specification']['optimization']}"
        matrix.setdefault(row["name"], {})[key] = row["status"]
    totals = Counter(row["status"] for row in rows)
    summary = dict(**run.metadata(), **library_binding(package, inputs), experiment=before,
                   experiment_unchanged=before == experiment_inputs(), jobs=args.jobs,
                   package_compilation=build, totals=totals, matrix=matrix)
    write_json(run.folder / "report.json", dict(**summary, records=rows))
    write_json(run.folder / "matrix.json", matrix)
    print(dict(totals))
    return int(not matrix or not summary["inputs_unchanged"] or not summary["experiment_unchanged"]
               or bool(summary["library_changes"]) or totals["failed"] != 0
               or any(len(routes) != 4 or len(set(routes.values())) != 1 for routes in matrix.values()))


if __name__ == "__main__":
    sys.exit(main())
