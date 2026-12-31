"""Host terminal shapes, validation, order and untouched suffixes."""

from std.testing import assert_equal, assert_true
from fp.arrays import Compact, Count, Dense, Expression, Prefix, Reduction, Scan, scan, indexed, run
from fp.algebra import SIMDSumMonoid
from fp.arrays import ParallelMonoid
from fp.functions import as_unary


struct Small(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def step(var carry: Int32, var x: Int32) -> Tuple[Int32, Int16]:
    return (2 * carry + x, Int16(carry - x))


def positive(var x: Int32) -> Bool:
    return x > 0


def divide(var x: Int32) -> Int32:
    return 60 // x


def rows[reverse: Bool, exclusive: Bool](n: Int) raises:
    var xs: List[Int32] = [2, 0, -1, 5, 1, 2]
    var starts: List[Int32] = [3, 7]
    var job = Expression(indexed(xs)).slice(0, 2 * n)
    var seeds = Expression(indexed(starts))
    var output = List[Int32](length=7, fill=-77)
    var final = List[Int32](length=3, fill=-77)
    var emitted = List[Int16](length=7, fill=-88)
    var states = List[Int32](length=3, fill=-88)
    var totals = Prefix[Small, reverse=reverse, exclusive=exclusive](2)
    var transition = scan[step, reverse=reverse](2)
    comptime assert type_of(totals) == Prefix[Small, reverse, exclusive]
    comptime assert type_of(transition) == Scan[Int32, Int32, Int16, step, reverse]
    run(job, totals, final, output)
    run(job, transition, seeds, states, emitted)
    for b in range(2):
        var acc = Int32(0)
        var state = starts[b]
        for i in range(n):
            var j = b*n + (n-1-i if reverse else i)
            assert_equal(output[j], acc if exclusive else acc + xs[j])
            assert_equal(emitted[j], Int16(state - xs[j]))
            acc += xs[j]
            state = 2 * state + xs[j]
        assert_equal(final[b], acc)
        assert_equal(states[b], state)
    assert_equal(output[2*n], Int32(-77))
    assert_equal(emitted[2*n], Int16(-88))
    assert_equal(final[2], Int32(-77))
    assert_equal(states[2], Int32(-88))
    run(job, Dense(), output)
    for i in range(2*n):
        assert_equal(output[i], xs[i])
    assert_equal(output[2*n], Int32(-77))
    var rejected = False
    try:
        assert_equal(run(job, Reduction[Small]()), final[0] + final[1])
    except:
        rejected = True
    assert_equal(rejected, n == 0)


@fieldwise_init
struct Emitted(Movable):
    var value: Int


def emit(var carry: Int, var x: Int32) -> Tuple[Int, Emitted]:
    return (carry + Int(x), Emitted(carry))


def owned_emissions() raises:
    var xs: List[Int32] = [1, 2, 3, 4]
    var starts: List[Int] = [10, 20]
    var ends: List[Int] = [-1, -1, -1]
    var outputs = List[Emitted]()
    for _ in range(5):
        outputs.append(Emitted(-1))
    run(Expression(indexed(xs)), scan[emit, reverse=True](2),
        Expression(indexed(starts)), ends, outputs)
    assert_equal(ends, [13, 27, -1])
    var expected: List[Int] = [12, 10, 24, 20, -1]
    for i in range(len(expected)):
        assert_equal(outputs[i].value, expected[i])


def main() raises:
    owned_emissions()
    for n in [0, 1, 3]:
        rows[False, False](n)
        rows[False, True](n)
        rows[True, False](n)
        rows[True, True](n)
    var xs: List[Int32] = [3, 0, -2, 5]
    var input = Expression(indexed(xs))
    var short = List[Int32](length=3, fill=-9)
    var failed = False
    try:
        run(input, Dense(), short)
    except:
        failed = True
    assert_true(failed)
    var selected = input^.select(as_unary(positive), as_unary(divide))
    assert_equal(run(selected, Count()), 2)
    failed = False
    try:
        _ = run(selected, Compact(), short)
    except:
        failed = True
    assert_true(failed)
    assert_equal(short, List[Int32](length=3, fill=-9))
    var dst = List[Int32](length=4, fill=-1)
    assert_equal(run(selected, Compact(), dst), 2)
    var expected: List[Int32] = [20, 12, -1, -1]
    assert_equal(dst, expected)
