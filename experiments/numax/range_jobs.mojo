"""Exercise structured logical items across compaction, ranges and grouping."""

from fp.numax import indexed
from fp.arrays import stage, ParallelMonoid
from fp.algebra import ProductMonoid
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from column_jobs import fields, decode
from segment_jobs import route
from coordinate_jobs import total
from view_jobs import accepts, guarded, amount, advance_opt, advance_result
from selection import expect_values
from ordered import Add

comptime Pair = Tuple[Int32, Int32]


struct Both(ParallelMonoid):
    comptime Algebra = ProductMonoid[Add.Algebra, Add.Algebra]


def score(x: Pair) -> Int32:
    return x[1]


def scores() -> type_of(total().contramap(score)):
    return total().contramap(score)


def large(var x: Pair) -> Bool:
    return x[0] > 2


def parity(var x: Pair) -> Int32:
    return x[0] % 2


def add(var a: Pair, var b: Optional[Int32]) -> Int32:
    return a[0] + amount(b^)


def step(var state: Pair, var x: Pair) -> Tuple[Pair, Int32]:
    return ((state[0] + x[0], state[1] + x[1]), state[0])


def check(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 3, 2]([1, 3, 0, 0, 2, 4], ctx)
    var pairs = indexed().filter[accepts]().map[fields]().compact(axis=1).run(x)
    assert_equal(pairs.ends().to_host(), [Int32(2), 2, 4])
    expect_values(pairs.values()[1].to_host(), [Int32(2), 4, 3, 5])
    var values = pairs.map[parity]()
    assert_equal(values.values().to_host(), [Int32(1), 1, 0, 0])
    var guarded_items = indexed().filter[accepts]().map[guarded]().compact(axis=1).run(x)
    assert_equal(guarded_items.map[amount]().values().to_host(), [Int32(12), 4, 6, 3])
    var routes = indexed().filter[accepts]().map[route]().compact(axis=1).run(x)
    assert_equal(routes.map[decode]().values().to_host(), [Int32(1), 1, 1, 1])
    var empty = indexed().filter[accepts]().map[fields]().compact(axis=1).run(empty_dyn[.int32, 2](2, 0, ctx=ctx))
    assert_equal(empty.ends().to_host(), [Int32(0), 0])
    assert_equal(empty.map[parity]().values().size(), 0)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    var (seen, (lo, hi)) = pairs.find[large]()
    assert_equal(seen.to_host(), [Int32(1), 0, 1])
    expect_values(lo.to_host(), [Int32(3), 0, 4])
    expect_values(hi.to_host(), [Int32(4), 0, 5])
    var (present, (ok, _, _)) = indexed().filter[accepts]().map[route]().last(axis=1).run(x)
    assert_equal(present.to_host(), [Int32(1), 0, 1])
    assert_equal(ok.to_host(), [Int32(1), 0, 1])
    assert_equal(pairs.fold[scores]().to_host(), [Int32(6), 0, 8])
    assert_equal(pairs.zip_with[add](guarded_items).values().to_host(), [Int32(13), 7, 8, 7])
    var input = Static[.int32, 5]([3, 4, 1, 6, 2], ctx)
    var (keys, sums) = indexed().map[fields]().group_by[scores](stage[parity]()).run(input)
    assert_equal(keys.to_host(), [Int32(1), 0])
    assert_equal(sums.to_host(), [Int32(6), 15])
    var seed = Static[.int32, 3]([1, 2, 4], ctx)
    var initial = indexed().map[fields]().run(seed)
    var selected = indexed().filter[accepts]().map[fields]().then(indexed().scan[step](3))
    var data = Static[.int32, 5]([1, 0, 3, 0, 4], ctx)
    var (states, before) = selected.run(initial, data)
    assert_equal(before.to_host(), [Int32(1), 2, 4])
    expect_values(states[0].to_host(), [Int32(2), 5, 8])
    var (final, output) = pairs.scan[step, True](initial)
    expect_values(final[0].to_host(), [Int32(5), 2, 10])
    expect_values(final[1].to_host(), [Int32(8), 3, 13])
    assert_equal(output.to_host(), [Int32(4), 1, 8, 4])
    var (_, more) = pairs.scan[step](final)
    assert_equal(more.to_host(), [Int32(5), 6, 10, 12])
    var ((a, b), (_, d)) = pairs.prefix[Both, True, True]()
    expect_values(a.to_host(), [Int32(4), 0, 6])
    expect_values(b.to_host(), [Int32(6), 0, 8])
    expect_values(d.to_host(), [Int32(4), 0, 5, 0])
    var opt = indexed().map[guarded]().run(seed)
    var (_, emissions) = values.scan[advance_opt](opt)
    assert_equal(emissions.to_host(), [Int32(13), 14, 3, 3])
    var results = indexed().map[route]().run(seed)
    var ((tags, payload, _), _) = values.scan[advance_result](results)
    assert_equal(tags.to_host(), [Int32(1), 1, 1])
    assert_equal(payload.to_host(), [Int64(1), 2, 0])
    var rejected = False
    try:
        var short = (seed.copy(), Static[.int32, 2](ctx))
        _ = pairs.scan[step](short)
    except e:
        rejected = "one seed" in String(e)
    assert_true(rejected)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
