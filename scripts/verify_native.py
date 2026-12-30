"""Run trusted, locally built Linux host clients in a fresh native-only root."""

import argparse
from pathlib import Path
import subprocess


def isolated_run(binary: Path):
    # An ELF import list misses late dlopen() and subprocesses. Expose only
    # this executable and its native link closure. No host process tree, home,
    # interpreter, site packages, shared cache or network service is visible.
    binary = binary.resolve(strict=True)
    libraries = subprocess.check_output(['ldd', binary], text=True)
    cmd = ['bwrap', '--unshare-all', '--die-with-parent', '--clearenv',
           '--ro-bind', '/proc/cpuinfo', '/proc/cpuinfo',
           '--dev', '/dev', '--tmpfs', '/tmp', '--setenv', 'HOME', '/tmp',
           '--chdir', '/tmp', '--ro-bind', binary, '/client']
    for line in libraries.splitlines():
        name, _, target = line.partition(' => ')
        path = (target or name).strip().rsplit(' (0x', 1)[0]
        if path.startswith('linux-vdso.'):
            continue
        lib = Path(path)
        if (not lib.is_absolute() or 'python' in lib.name.lower()
                or 'python' in lib.resolve().name.lower()):
            raise ValueError(f'Unexpected dependency of {binary}: {line}')
        cmd.extend(['--ro-bind', lib, lib])
    subprocess.run([*cmd, '/client'], check=True, timeout=120)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('clients', type=Path, nargs='+')
    for client in parser.parse_args().clients:
        isolated_run(client)
        print('PASS', client)
