"""Shared release tooling: bounded commands, immutable inputs and strict outcomes."""
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
PIN = 'Mojo 1.3.0 (421b1046)'


def _appledouble_files(root):
    """macOS writes binary "._name" companions when it copies files to a
    non-Apple volume. Every source, fixture and document glob would read them,
    so the tooling refuses to run rather than build a wrong inventory."""
    found = []
    for folder, directories, files in os.walk(root):
        directories[:] = [d for d in directories if d not in ('.git', '.pixi', '.cache', '__pycache__')]
        found += [Path(folder, name) for name in files if name.startswith('._')]
    return found


if _stray := _appledouble_files(ROOT):
    raise SystemExit(f'{len(_stray)} macOS AppleDouble files (for example {_stray[0].relative_to(ROOT)}) '
                     "would be read as project files; remove them with: find . -name '._*' -not -path './.pixi/*' -delete")
CRASH = re.compile(r'Stack dump:|PLEASE submit a bug report|LLVM ERROR:|Assertion .*failed|Segmentation fault', re.I)


def positive_int(text):
    """Shared argparse conversion for bounded compilation/worker policies."""
    value = int(text)
    if value <= 0:
        raise ValueError('must be positive')
    return value


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2).replace(str(ROOT), '<PROJECT>') + '\n')


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs(root=ROOT):
    paths = [p for folder in ('src', 'recipe', 'tests', 'scripts', 'benchmarks', '.github')
             for p in (root / folder).rglob('*') if (p.is_file() or p.is_symlink()) and '__pycache__' not in p.parts]
    paths += [p for p in (root / 'docs').rglob('*') if (p.is_file() or p.is_symlink()) and '__pycache__' not in p.parts]
    # Include the optional tensor clients and their pins, excluding local Pixi environments.
    for pattern in ("*.mojo", "pixi.toml", "pixi.lock"):
        paths.extend((root / "experiments/numax").glob(pattern))
    paths += [root / name for name in ('README.md', 'pixi.toml', 'pixi.lock')]
    paths += [root / 'mkdocs.yml'] if (root / 'mkdocs.yml').is_file() else []
    def digest(path):
        if not path.is_symlink():
            return sha(path)
        # Shared fixture directories are walked at their real repository path.
        # Also record alias routing so retargeting a link changes the snapshot.
        data = b'symlink\0' + os.readlink(path).encode()
        if path.is_file():
            data += b'\0' + path.read_bytes()
        return hashlib.sha256(data).hexdigest()
    return {str(p.relative_to(root)): digest(p) for p in sorted(paths)}


def input_changes(before, after):
    return sorted(k for k in before.keys() | after.keys() if before.get(k) != after.get(k))


def reserve_output(output):
    """Atomically reserve a fresh report directory, including concurrent starts."""
    folder = (ROOT / output).resolve()
    if not folder.is_relative_to(ROOT):
        raise ValueError('Output must remain within the project')
    folder.mkdir(parents=True, exist_ok=False)
    return folder


def binary_directory(folder, label):
    """Keep unique executable directories inside each retained run bundle."""
    folder = Path(folder).resolve()
    if not folder.is_relative_to(ROOT):
        raise ValueError('Executable directory must remain within the project')
    parent = folder / 'executables'
    parent.mkdir(parents=True, exist_ok=True)
    identity = hashlib.sha256(str(folder.resolve()).encode()).hexdigest()[:16]
    return Path(tempfile.mkdtemp(prefix=f'{label}-{identity}-', dir=parent))


def isolated_cache(directory):
    """Point Mojo at a task-owned compilation cache below directory.

    Returns the child environment and the verified cache location. Callers own
    removal of directory; user and project caches are never touched.
    """
    env = dict(os.environ, MODULAR_CACHE_DIR=str(directory))
    location = Path(subprocess.check_output(['mojo', '--print-cache-location'], env=env, text=True).strip())
    if not location.resolve().is_relative_to(Path(directory).resolve()):
        raise RuntimeError(f'Cache isolation failed: {location}')
    return env, location


def cache_populated(location):
    return Path(location).exists() and any(Path(location).rglob('*'))


def timed_argv(argv):
    """Native resource accounting, independent of the historical benchmark profile."""
    system = platform.system()
    if system not in ('Darwin', 'Linux'):
        raise RuntimeError('Resource accounting requires Linux or macOS')
    executable = '/usr/bin/time' if Path('/usr/bin/time').is_file() else shutil.which('time')
    if executable is None:
        raise RuntimeError('Resource accounting requires the native time executable (GNU time on Linux)')
    return [executable, '-l' if system == 'Darwin' else '-v', *map(str, argv)]


def _linux_tree_rss(pid, proc_root=Path('/proc')):
    """Sum a process tree from a parent-PID snapshot, including threaded spawns.

    Some Linux proc mounts omit task/*/children; even when present, a leader's
    children file omits children created by its other threads. Status PPid is
    available on both mounts. Only this command and its descendants contribute
    to the memory total; unrelated entries reconstruct the parent-PID index.
    """
    children, resident = {}, {}
    for entry in proc_root.iterdir():
        if not entry.name.isdecimal():
            continue
        try:
            status = (entry / 'status').read_text()
        except (FileNotFoundError, ProcessLookupError, PermissionError):
            continue
        parent = re.search(r'^PPid:\s+(\d+)', status, re.M)
        if parent is None:
            continue
        child = int(entry.name)
        children.setdefault(int(parent[1]), []).append(child)
        match = re.search(r'^VmRSS:\s+(\d+)\s+kB', status, re.M)
        resident[child] = int(match[1]) * 1024 if match else 0
    return _tree_total(pid, children, resident)


def _darwin_tree_rss(pid, snapshot=None):
    """Sum a process tree from one `ps` snapshot of every process's parent and RSS.

    macOS has no /proc; `ps -axo pid=,ppid=,rss=` lists each process with its
    parent and its resident set in KiB. A process that exits between the
    snapshot's rows is simply absent.
    """
    if snapshot is None:
        snapshot = subprocess.run(['ps', '-axo', 'pid=,ppid=,rss='], capture_output=True,
                                  text=True, check=True).stdout
    children, resident = {}, {}
    for line in snapshot.splitlines():
        fields = line.split()
        if len(fields) != 3 or not all(field.isdecimal() for field in fields):
            continue
        child, parent, kilobytes = map(int, fields)
        children.setdefault(parent, []).append(child)
        resident[child] = kilobytes * 1024
    return _tree_total(pid, children, resident)


def _tree_total(pid, children, resident):
    """Add the resident bytes of `pid` and every descendant in a parent-PID index."""
    pending, seen, total = [pid], set(), 0
    while pending:
        child = pending.pop()
        if child in seen:
            continue
        seen.add(child)
        total += resident.get(child, 0)
        pending.extend(children.get(child, ()))
    return total


def _tree_rss(pid):
    return _darwin_tree_rss(pid) if platform.system() == 'Darwin' else _linux_tree_rss(pid)


def command(argv, log, timeout=180, env=None, timed=False, memory_limit_bytes=None,
            rss_samples_log=None, rss_interval_seconds=5):
    """Kill the whole process group on timeout; retain stdout and stderr separately."""
    if memory_limit_bytes is not None:
        if type(memory_limit_bytes) is not int or memory_limit_bytes <= 0:
            raise ValueError('Memory limit must be a positive byte count')
        if platform.system() not in ('Darwin', 'Linux'):
            raise RuntimeError('RSS budget enforcement requires Linux or macOS')
    actual = timed_argv(argv) if timed else list(map(str, argv))
    samples = None
    if rss_samples_log is not None:
        if (memory_limit_bytes is None or type(rss_interval_seconds) not in (int, float)
                or not math.isfinite(rss_interval_seconds) or rss_interval_seconds <= 0):
            raise ValueError('RSS samples require a memory budget and positive interval')
        rss_samples_log = Path(rss_samples_log).resolve()
        if not rss_samples_log.is_relative_to(ROOT):
            raise ValueError('RSS samples must remain within the project')
        rss_samples_log.parent.mkdir(parents=True, exist_ok=True)
        samples = rss_samples_log.open('x')
    start = time.perf_counter()
    try:
        process = subprocess.Popen(actual, cwd=ROOT, text=True, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, start_new_session=True, env=env)
    except Exception:
        if samples is not None:
            samples.close()
        raise
    expired, memory_exceeded, sampled_peak = False, False, 0
    next_sample = 0
    try:
        while True:
            elapsed = time.perf_counter() - start
            if memory_limit_bytes is not None:
                resident = _tree_rss(process.pid)
                sampled_peak = max(sampled_peak, resident)
                memory_exceeded = sampled_peak > memory_limit_bytes
                if samples is not None and elapsed >= next_sample:
                    samples.write(json.dumps(dict(elapsed_seconds=elapsed, rss_bytes=resident)) + '\n')
                    samples.flush()
                    next_sample = elapsed + rss_interval_seconds
            remaining = timeout - elapsed
            expired = remaining <= 0
            if expired or memory_exceeded:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                out, err = process.communicate()
                break
            try:
                out, err = process.communicate(timeout=min(remaining, .1) if memory_limit_bytes else remaining)
                break
            except subprocess.TimeoutExpired:
                continue
    finally:
        if samples is not None:
            samples.close()
    log.parent.mkdir(parents=True, exist_ok=True)
    marker = ('\nTIMEOUT\n' if expired else '') + ('\nMEMORY LIMIT\n' if memory_exceeded else '')
    log.write_text((out + err + marker).replace(str(ROOT), '<PROJECT>'))
    rss = re.search(r'(\d+)\s+maximum resident set size', err) if timed else None
    linux_rss = re.search(r'Maximum resident set size \(kbytes\):\s*(\d+)', err) if timed else None
    peak = int(rss[1]) if rss else int(linux_rss[1]) * 1024 if linux_rss else None
    record = dict(command=actual, exit_code=process.returncode, timeout=expired,
                memory_limit_bytes=memory_limit_bytes, memory_limit_exceeded=memory_exceeded,
                sampled_tree_peak_rss_bytes=sampled_peak or None,
                crashed=bool(CRASH.search(out + err)) or (process.returncode < 0 and not expired and not memory_exceeded),
                seconds=time.perf_counter() - start, stdout=out, stderr=err,
                peak_rss_bytes=peak, log=str(log.resolve().relative_to(ROOT)))
    if samples is not None:
        record.update(rss_samples_log=str(rss_samples_log.relative_to(ROOT)),
                      rss_samples_sha256=sha(rss_samples_log),
                      rss_interval_seconds=rss_interval_seconds)
    return record


# Only compiler diagnostics supply evidence. Paths, source echoes, import
# chains, carets and the driver's final "failed to parse" do not.
_DIAGNOSTIC = re.compile(r'^(\S.*?\.mojo):(\d+)(?::\d+)?: (error|note): (.+)$', re.M)


def _rejected(output, expected, source, root):
    if not isinstance(expected, (list, tuple)) or not expected:
        return False
    errors, messages, assertions = [], [], []
    output = normalized(output, root)
    fixture = normalized(source, root).removeprefix('<PROJECT>/') if source else None
    for diagnostic in _DIAGNOSTIC.finditer(output):
        path, line, kind, message = diagnostic.groups()
        if kind == 'error':
            # A few ABI probes deliberately exercise a known compiler
            # limitation. Require its exact text and the fixture location.
            if message.startswith('TODO:') and f'@{line} {message}' not in expected:
                return False
            if message.startswith('internal compiler error'):
                return False
            if fixture and path.removeprefix('<PROJECT>/') != fixture:
                return False
            errors.append((line, message))
        elif message.rstrip() == 'constraint failed:':
            # Without a custom message Mojo prints the failed assertion
            # directly under this empty note. Only a full assertion marker
            # may use it. Ordinary markers never match the source excerpt.
            start = diagnostic.end() + 1
            end = output.find('\n', start)
            assertions.append(output[start:end if end >= 0 else None].strip())
        messages.append(message)
    # Legacy fixtures expect one primary. For multi-error programs each
    # primary must be explicitly accounted for, in diagnostic order.
    pinned = 0
    for marker in expected:
        if not isinstance(marker, str) or not marker.strip():
            return False
        if marker.startswith('@'):
            match = re.fullmatch(r'@([1-9]\d*) (\S.*)', marker)
            if not match or not source or pinned >= len(errors):
                return False
            line, message = errors[pinned]
            if line != match[1] or match[2] not in message:
                return False
            pinned += 1
        elif marker.startswith('comptime assert '):
            if marker not in assertions:
                return False
        elif not any(marker in message for message in messages):
            return False
    return len(errors) == (pinned or 1)


def accepted(record, expected_errors=None, *, source=None, root=ROOT):
    # Re-evaluate the diagnostic as well as flags: child reports cannot turn a
    # fatal compiler message into a pass by omitting or falsifying metadata.
    if not isinstance(record, dict) or any(k not in record for k in
            ('timeout', 'crashed', 'exit_code', 'stdout', 'stderr')):
        return False
    if (record['timeout'] is not False or record['crashed'] is not False
            or record.get('memory_limit_exceeded', False) is not False
            or not isinstance(record['stdout'], str) or not isinstance(record['stderr'], str)):
        return False
    if type(record['exit_code']) is not int:
        return False
    if CRASH.search(record['stdout'] + record['stderr']):
        return False
    if expected_errors is None:
        return record['exit_code'] == 0
    return (record['exit_code'] == 1
            and _rejected(record['stdout'] + '\n' + record['stderr'], expected_errors, source, root))


def environment(*, measured=False):
    """Identify supported functional hosts; measurement admission stays narrower."""
    version = subprocess.check_output(['mojo', '--version'], text=True).strip()
    system, machine = platform.system(), platform.machine()
    if version != PIN or (system, machine) not in {('Darwin', 'arm64'), ('Linux', 'x86_64')}:
        raise RuntimeError(f'Requires {PIN} on macOS arm64 or Linux x86-64; found {version}, {platform.platform()}')
    if measured and (system, machine) != ('Darwin', 'arm64'):
        raise RuntimeError('Measurements require the pinned macOS arm64 profile; use --functional-only on Linux')
    if system == 'Darwin':
        cpu = subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip()
    else:
        cpu = next((line.split(':', 1)[1].strip() for line in Path('/proc/cpuinfo').read_text().splitlines()
                    if line.startswith('model name')), platform.processor() or machine)
    return dict(compiler=version, platform=platform.platform(), machine=platform.machine(),
                cpu=cpu,
                target=subprocess.check_output(['mojo', 'build', '--print-effective-target'], text=True).strip(),
                pixi=subprocess.check_output(['pixi', '--version'], text=True).strip())


def normalized(value, root=ROOT):
    return str(value).replace(str(root), '<PROJECT>')


def resolved(value, root=ROOT):
    return root / str(value).replace('<PROJECT>', str(root))


def audit_command(record, root=ROOT):
    """Bind stdout/stderr to the separately retained raw log, even for rejects."""
    try:
        log = resolved(record['log'], root).resolve()
        if not log.is_relative_to(root.resolve()) or not log.is_file(): return False
        raw = (record['stdout'] + record['stderr'] + ('\nTIMEOUT\n' if record['timeout'] else '')
               + ('\nMEMORY LIMIT\n' if record.get('memory_limit_exceeded') else ''))
        if 'rss_samples_log' in record:
            samples = resolved(record['rss_samples_log'], root).resolve()
            if (not samples.is_relative_to(root.resolve()) or not samples.is_file()
                    or sha(samples) != record.get('rss_samples_sha256')):
                return False
        return log.read_text() == normalized(raw, root)
    except (KeyError, TypeError, OSError):
        return False
