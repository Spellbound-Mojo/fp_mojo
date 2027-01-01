"""Shared source-splicing and CLI helpers for fp_mojo overload generators."""

from __future__ import annotations

import argparse
from pathlib import Path
from typing import Callable, Iterable

from fp_tools.runtime import ROOT


def splice_source(
    source: str,
    text: str,
    start_marker: str,
    end_marker: str,
    header: str = '',
) -> str:
    """Replace the marked generated region in `source` without altering surrounding code."""
    start = source.index(start_marker)
    end = source.index(end_marker, start) + len(end_marker)
    return source[:start] + start_marker + header + text + end_marker + source[end:]


def spliced(
    path: Path,
    text: str,
    start_marker: str,
    end_marker: str,
    header: str = '',
) -> str:
    """Read `path` and replace the marked generated region."""
    return splice_source(path.read_text(), text, start_marker, end_marker, header)


def sync_targets(
    targets: Iterable[tuple[Path, str]],
    *,
    check: bool = False,
    script_name: str = '',
    root: Path = ROOT,
) -> tuple[int, list[str]]:
    """Verify or write `(path, expected)` pairs.

    In `check` mode no file is modified; returns exit code 1 if any target is
    out of date, 0 otherwise.
    """
    stale: list[str] = []
    for path, expected in targets:
        if path.read_text() != expected:
            try:
                label = str(path.relative_to(root))
            except ValueError:
                label = str(path)
            stale.append(label)
            if not check:
                path.write_text(expected)
    if check and stale:
        origin = f' with {script_name}' if script_name else ''
        print(f'Out of date{origin}:', ', '.join(stale))
        return 1, stale
    status = 'checked' if check else 'updated' if stale else 'unchanged'
    print(status, ', '.join(stale))
    return 0, stale


def run_generator_cli(
    description: str | None,
    targets_fn: Callable[[], Iterable[tuple[Path, str]]],
    *,
    script_name: str = '',
) -> int:
    """Standard `--check` / write CLI shared by standalone generator scripts."""
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument(
        '--check',
        action='store_true',
        help='Fail if the sources differ from the generator instead of writing',
    )
    args = parser.parse_args()
    code, _ = sync_targets(targets_fn(), check=args.check, script_name=script_name)
    return code
