"""Combine align, scan_map, partition_map, run_lengths, and multi-metric folds on a stream."""
from std.testing import assert_equal
from fp.data import Both, Err, Ior, Left, NonEmptyList, Ok, Result, Right
from fp.iteration import (
    Unbounded,
    count,
    group_by,
    iterated,
    maximum,
    minimum,
    reduce_non_empty,
    sum,
)


@fieldwise_init
struct WindowState(Movable):
    var running_sum: Int
    var count: Int


@fieldwise_init
struct Sample(Copyable, Movable):
    var bucket: Int
    var delta: Int


def align_delta(var pair: Ior[Int, Int]) -> Int:
    """Compute actual - baseline; treat missing baseline as 0 and missing actual as -baseline."""
    if pair.isa[Left[Int]]():
        return pair[Left[Int]].value
    if pair.isa[Right[Int]]():
        return -pair[Right[Int]].value
    var both = pair^.unwrap[Both[Int, Int]]()
    return both.left - both.right


def classify(var delta: Int) -> Result[Int, Int]:
    if delta >= 0:
        return Ok(delta)
    return Err(delta)


def bucket_of(sample: Sample) -> Int:
    return sample.bucket


def delta_of(sample: Sample) -> Int:
    return sample.delta


def sample_totals() -> type_of((sum() & count()).contramap(delta_of)):
    return (sum() & count()).contramap(delta_of)


def max_two(var a: Int, var b: Int) -> Int:
    return a if a >= b else b


def main() raises:
    var actual: List[Int] = [12, 10, 15, 8, 20]
    var baseline: List[Int] = [10, 12, 15]

    # 1. Align unequal sensors without truncating the trailing actual readings.
    var deltas = iterated(actual^).align_with(baseline^, align_delta).to_list()
    assert_equal(deltas, [2, -2, 0, 8, 20])

    # 2. Thread a move-only carry through `scan_map` to emit running averages as text.
    def track(var state: WindowState, var d: Int) -> Tuple[WindowState, String]:
        state.running_sum += d
        state.count += 1
        var avg = state.running_sum // state.count
        var tag = String("n=", state.count, " avg=", avg)
        return (state^, tag^)

    var summaries = iterated(deltas.copy()).scan_map(WindowState(0, 0), track).to_list()
    assert_equal(summaries[0], "n=1 avg=2")
    assert_equal(summaries[4], "n=5 avg=5")

    # 3. Split non-negative vs. negative deltas lazily with `partition_map`.
    var (gains_it, drops_it) = iterated(deltas.copy()).partition_map(classify, buffer=Unbounded())
    var gains = iterated(gains_it^).to_list()
    var drops = iterated(drops_it^).to_list()
    assert_equal(gains, [2, 0, 8, 20])
    assert_equal(drops, [-2])

    # 4. Compress consecutive equal status codes with `run_lengths`.
    var codes: List[Int] = [200, 200, 200, 503, 503, 200]
    var runs = iterated(codes^).run_lengths().to_list()
    assert_equal(len(runs), 3)
    assert_equal(runs[0][0], 200)
    assert_equal(runs[0][1], 3)

    # 5. Compute sum, count, min, max, and per-bucket stats in one pass with `&` folds.
    var samples = List[Sample]()
    samples.append(Sample(0, 2))
    samples.append(Sample(1, -2))
    samples.append(Sample(0, 8))
    samples.append(Sample(1, 20))
    var (total, n, lo, hi) = iterated(deltas^).fold(sum(), count(), minimum(), maximum())
    var by_bucket = iterated(samples^).fold(group_by(bucket_of, sample_totals))
    assert_equal(total, 28)
    assert_equal(n, 5)
    assert_equal(lo.value(), -2)
    assert_equal(hi.value(), 20)
    assert_equal(by_bucket[0][0], 10)  # bucket 0: 2 + 8
    assert_equal(by_bucket[1][0], 18)  # bucket 1: -2 + 20

    # 6. Total reduction with NonEmptyList (no Optional needed).
    var guaranteed = NonEmptyList(10, List[Int]([25, 15]))
    var peak = reduce_non_empty(guaranteed^, max_two)
    assert_equal(peak, 25)

    print("summaries last:", summaries[4])
    print("gains:", gains, "drops:", drops)
    print("runs:", len(runs), runs[0][0], "x", runs[0][1])
    print("fold:", total, n, lo.value(), hi.value(), "peak:", peak)
