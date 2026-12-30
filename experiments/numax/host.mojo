"""Run the same numerical jobs on the two host backends."""

from fp.arrays import Backend, Executor
from jobs import statistics


def main() raises:
    var ex = Executor()
    for backend in [Backend.scalar, Backend.simd]:
        ex.force = backend
        statistics(ex)
