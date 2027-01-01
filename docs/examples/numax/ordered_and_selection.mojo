"""Ordered monoid reductions, prefixes, seeded scans, and guarded selection on NuMax tensors."""
from std.testing import assert_equal
from numax.core.tensor import Static, asarray
from fp.algebra import Monoid
from fp.arrays import Above, ParallelMonoid, add, stage
from fp.functions import flow
from fp.iteration import iterated, sum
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

    # Keep both axes while changing the type at each coordinate.
    var matrix = Static[.int32, 2, 2]([2, 3, 4, 5])
    var quotients = indexed().map[ratio]().run(matrix)
    assert_equal(quotients.dim_at(0), 2)
    assert_equal(quotients.dim_at(1), 2)
    assert_equal(quotients.to_host(), [Int64(60), 40, 30, 24])

    print("first nonzero:", first, "row sums:", totals.to_host()[0], totals.to_host()[1])
    print("scan finals:", finals.to_host()[0], finals.to_host()[1])
    print("guarded matches:", count, "first quotient:", matches.to_host()[0])
