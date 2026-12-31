"""Full and partial input packs share one ordered binary computation."""

from std.testing import assert_equal, assert_true
from fp.algebra import Monoid
from fp.arrays import ParallelMonoid, Prefix, Above, Compact, Count, Dense, Reduction, indexed, run, stage
from fp.iteration._packs import _can_pack, _pack_width
from fp.iteration._pack_policy import _eligible, _use_packs
from test_array_terminals import Small, divide


def add_one(var x: Int16) -> Int32:
    return Int32(x) + 1


def difference(var x: Int32, var y: Int16) -> Int32:
    return x - Int32(y)


def twice(var x: Int32) -> Int32:
    return x * 2


struct First(Monoid):
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        return 0

    @staticmethod
    def combine(var left: Int32, var right: Int32) -> Int32:
        return left if left else right


struct Ordered(ParallelMonoid):
    comptime Algebra = First


def pair(var x: Int16, var y: Int16) -> Tuple[Int16, Int16]:
    return (x, y)


def main() raises:
    # The first nonzero element depends on operand order even in reverse.
    var keys: List[Int32] = [1, 2, 3, 4, 5, 0]
    var ordered = indexed().bind(indexed(keys))
    var answer: List[Int32] = [-1, -1]
    var prefixes = List[Int32](length=6, fill=-1)
    run(ordered, Prefix[Ordered, True, True](2), answer, prefixes)
    assert_equal(answer, [Int32(1), 4])
    assert_equal(prefixes, [Int32(2), 3, 0, 5, 0, 0])
    run(ordered, Prefix[Ordered, False, False](2), answer, prefixes)
    assert_equal(answer, [Int32(1), 4])
    assert_equal(prefixes, [Int32(1), 1, 1, 4, 4, 4])

    var xs = List[Int16]()
    var ys = List[Int16]()
    for i in range(2100):
        xs.append(Int16(i % 7))
        ys.append(Int16(i % 5))
    var structured = indexed[0]().zip_with(indexed[1](), stage[pair]()).bind(
        indexed(xs), indexed(ys)
    )
    assert_true(not _can_pack(structured._binding._view))
    var pairs = List[Tuple[Int16, Int16]](length=len(xs), fill=(Int16(0), Int16(0)))
    run(structured, Dense(), pairs)
    for i in range(len(xs)):
        assert_equal(pairs[i], (xs[i], ys[i]))
    for stride in [1, 2]:
        for n in [0, 1, 3, 4, 5, 7, 8, 9, 15, 16, 17, 1023, 1024, 1025, 1031]:
            var job = indexed[0]().slice(1, 1040).map(stage[add_one]()).zip_with(
                indexed[1]().slice(2, 2 + n * stride, stride), stage[difference]()
            ).map(stage[twice]()).map(stage[twice]())
            var dense = job.bind(indexed(xs), indexed(ys))
            assert_equal(len(dense), n)
            ref v = dense._binding._view
            comptime w = _pack_width[type_of(v), .int32]()
            assert_equal(_eligible[w](v), w > 1 and n >= w and _can_pack(v))
            assert_true(_can_pack(v) == (stride == 1 or n < 2))
            if n >= 1024:
                assert_true(_use_packs[.int32, w](v) == (stride == 1 and w > 1))
            var output = List[Int32](length=n + 1, fill=-99)
            run(dense, Dense(), output)
            var total = Int32(0)
            var expected = List[Int32]()
            for i in range(n):
                var x = (Int32(xs[1 + i]) + 1 - Int32(ys[2 + i * stride])) * 4
                assert_equal(output[i], x)
                total += x
                if x > 0:
                    expected.append(60 // x)
            if n:
                assert_equal(run(dense, Reduction[Small]()), total)
                var first = Int32(0)
                for i in range(n):
                    if output[i]:
                        first = output[i]
                        break
                assert_equal(run(dense, Reduction[Ordered]()), first)
            var kept = dense^.select(Above[.int32](0), stage[divide]())
            assert_equal(run(kept, Count()), len(expected))
            assert_equal(run(kept, Compact(), output), len(expected))
            for i in range(len(expected)):
                assert_equal(output[i], expected[i])
            assert_equal(output[n], Int32(-99))
