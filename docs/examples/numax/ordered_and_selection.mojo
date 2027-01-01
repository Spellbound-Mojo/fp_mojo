"""Ordered monoid reductions, prefixes, seeded scans, and guarded selection on NuMax tensors."""
from std.testing import assert_equal
from numax.core.tensor import Static, asarray
from fp.algebra import Monoid
from fp.arrays import Above, ParallelMonoid, add, stage
from fp.functions import flow
from fp.iteration import iterated, sum, count
from fp.numax import indexed


struct FirstNonZero(Monoid):
    """Associative, non-commutative combiner that keeps the first nonzero value."""
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        return 0

    @staticmethod
    def combine(var left: Int32, var right: Int32) -> Int32:
        return left if left != 0 else right


struct OrderedFirst(ParallelMonoid):
    comptime Algebra = FirstNonZero


def advance(var carry: Int32, var item: Int16) -> Tuple[Int32, Float32]:
    return (carry + Int32(item), Float32(carry))


def ratio(var x: Int32) -> Int64:
    return 120 // Int64(x)


def first_two() -> type_of(sum[.int32, 1]().take(2)):
    return sum[.int32, 1]().take(2)


def summary() -> type_of(sum[.int32, 1]() & count[Int32]()):
    return sum[.int32, 1]() & count[Int32]()


def normalize(var value: Float32, var total: Float32) -> Float32:
    return value / total


def delta(var x: Int32, var value: Int32) -> Int32:
    return x - value


def positive_ratio(var x: Int32) -> Optional[Int64]:
    if x > 0:
        return Optional(ratio(x))
    return None


def subtract(var value: Float32, var center: Float32) -> Float32:
    return value - center


def square(var value: Float32) -> Float32:
    return value * value


def main() raises:
    # 1. Ordered reduction and per-row prefix with a non-commutative ParallelMonoid.
    var raw_vals: List[Int32] = [0, 7, 3, 0, 0, 5]
    var raw = asarray(raw_vals^)
    var first = indexed().combine_all[OrderedFirst]().run(raw)
    assert_equal(first, Int32(7))

    var (totals, prefixes) = indexed().prefix[OrderedFirst](rows=2).run(raw)
    assert_equal(totals.to_host(), [Int32(7), 5])
    assert_equal(prefixes.to_host(), [Int32(0), 7, 7, 0, 0, 5])

    # The third position of each row is never pulled.
    indexed().fold_rows[first_two](2).run_into(totals, raw)
    assert_equal(totals.to_host(), [Int32(7), 0])

    # Count and sum the positive values within each original row.
    var positive = indexed().filter(Above(Int32(0)))
    var (amounts, sizes) = positive^.fold_rows[summary](2).run(raw)
    assert_equal(amounts.to_host(), [Int32(10), 5])
    assert_equal(sizes.to_host(), [Int(2), 1])

    # Reuse the completed prefix buffer. A short write keeps its suffix.
    indexed().take(2).map(add(Int32(1))).run_into(prefixes, raw)
    assert_equal(prefixes.to_host(), [Int32(1), 8, 7, 0, 0, 5])

    # 2. Per-row reverse seeded scan with distinct carry, input, and emission dtypes.
    var seeds = Static[DType.int32, 2]([10, 20])
    var items = Static[DType.int16, 6]([1, 2, 3, -4, 5, -6])
    var (finals, emitted) = indexed().scan[advance, reverse=True](rows=2).run(seeds, items)
    assert_equal(finals.to_host(), [Int32(16), 15])
    assert_equal(emitted.to_host(), [Float32(15.0), 13.0, 10.0, 19.0, 14.0, 20.0])

    # 3. Guarded vector selection: rejected zeros never reach `ratio`.
    var div_vals: List[Int32] = [0, 3, -2, 5, 0, 10]
    var transform = flow(stage[ratio](), add(Int64(3)))
    var host = iterated(div_vals.copy()).filter(lambda x: x > 0).map(transform).to_list()
    var divisors = asarray(div_vals^)
    var shifted = indexed().filter(Above(Int32(0))).map(transform^)
    assert_equal(shifted.run(divisors).to_host(), host)
    assert_equal(host, [Int64(43), 27, 15])
    var query = indexed().filter(Above(Int32(0))).map[ratio]()
    var total = indexed().filter(Above(Int32(0))).map[ratio]().sum()
    assert_equal(total.run(divisors), Int64(76))
    assert_equal(shifted^.sum().run(divisors), Int64(85))
    var buffer = Static[.int64, 6](divisors.context())
    var written = query.run_into(buffer, divisors)
    assert_equal(written, 3)
    assert_equal(buffer.to_host(), [Int64(40), 24, 12, 0, 0, 0])
    var matches = query.run(divisors)
    var count = query^.count().run(divisors)
    assert_equal(matches.to_host(), [Int64(40), 24, 12])
    assert_equal(count, 3)

    # The optional result stays local to a position.
    var accepted = indexed().filter_map[positive_ratio]().run(divisors)
    assert_equal(accepted.to_host(), matches.to_host())

    # Supply the completed sum as a borrowed singleton, without reading it.
    var scalar = Static[.int32, 1](raw.context())
    indexed().sum().run_into(scalar, raw)
    var differences = indexed().zip_with[delta](indexed[1]().broadcast())
    var centered = differences.run(raw, scalar)
    assert_equal(centered.to_host(), [Int32(-15), -8, -12, -15, -15, -10])

    # Each branch produces an ordinary vector, with its own dtype.
    var branches = indexed().fork(add(Int32(1)), stage[ratio]())
    var (next, inverse) = branches.run(Static[.int32, 2]([3, 5]))
    assert_equal(next.to_host(), [Int32(4), 6])
    assert_equal(inverse.to_host(), [Int64(40), 24])

    # Keep both axes while changing the type at each coordinate.
    var matrix = Static[.int32, 2, 2]([2, 3, 4, 5])
    var row_sums = indexed().sum(axis=1).run(matrix)
    var column_sums = indexed().sum(axis=0).run(matrix)
    assert_equal(row_sums.to_host(), [Int32(5), 9])
    assert_equal(column_sums.to_host(), [Int32(6), 8])
    var heads = indexed().fold_rows[first_two]().run(matrix)
    assert_equal(heads.to_host(), row_sums.to_host())
    var quotients = indexed().map[ratio]().run(matrix)
    assert_equal(quotients.dim_at(0), 2)
    assert_equal(quotients.dim_at(1), 2)
    assert_equal(quotients.to_host(), [Int64(60), 40, 30, 24])

    # Normalize by the sum of each row. Both totals stay on the input device.
    var weights = Static[.float32, 2, 2]([1, 3, 4, 4])
    var sums = indexed().sum(axis=1).run(weights)
    var fractions = indexed().zip_with[normalize](indexed[1]().broadcast(axis=1))
    assert_equal(fractions.run(weights, sums).to_host(), [Float32(0.25), 0.75, 0.5, 0.5])
    var (means, variances) = indexed().mean_variance(axis=1).run(weights)
    var deviations = indexed().zip_with[subtract](indexed[1]().broadcast(axis=1))
    var squared = deviations^.map[square]().sum(axis=1).run(weights, means)
    assert_equal(means.to_host(), [Float32(2), 4])
    assert_equal(variances.to_host(), [Float32(1), 0])
    assert_equal(squared.to_host(), [Float32(2), 0])

    var hits = indexed().filter(Above(Int32(3))).count(axis=0).run(matrix)
    assert_equal(hits.to_host(), [Int32(1), 1])
    var firsts = indexed().combine_all[OrderedFirst](axis=1).run(matrix)
    assert_equal(firsts.to_host(), [Int32(2), 4])

    print("first nonzero:", first, "row sums:", totals.to_host()[0], totals.to_host()[1])
    print("scan finals:", finals.to_host()[0], finals.to_host()[1])
    print("guarded matches:", count, "first quotient:", matches.to_host()[0])
