"""Explicit timing of completed native calls. No global state or policy."""

from std.benchmark import keep
from std.time import perf_counter_ns


@fieldwise_init
struct _Timing(Copyable):
    var first: Int
    var warm: Float64


def _calls(length: Int) -> Int:
    return max(4, min(32, 65536 // max(1, length)))


@no_inline
def _measure[
    E: Movable & Deinitable, R: Movable & Deinitable, F: def(mut E) raises -> R,
](mut executor: E, run: F, calls: Int) raises -> Tuple[_Timing, R]:
    """Return first-call ns, median warm ns per call and the first result for verification."""
    var begin = perf_counter_ns()
    var initial = run(executor)
    var first = perf_counter_ns() - begin
    var samples = List[Float64](capacity=5)
    for _ in range(5):
        var start = perf_counter_ns()
        for _ in range(calls):
            keep(run(executor))
        samples.append(Float64(perf_counter_ns() - start) / Float64(calls))
    sort(samples)
    return (_Timing(first, samples[2]), initial^)
