"""Exercise native item types before and after an explicit storage boundary."""

from fp.numax import indexed
from fp.arrays import Above, stage
from fp.data import Result
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from selection import expect_values
from view_jobs import accepts, guarded, amount, add_fields
from segment_jobs import route
from coordinate_jobs import total, shift


def fields(var x: Int32) -> Tuple[Int32, Int32]:
    return (x, x + 1)


def decode(var x: Result[Int64, Int32]) -> Int32:
    return 1 if x.is_ok() else 0


def key(var t: Tuple[Int32, Int32]) -> Int32:
    return t[0]


def check(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 4]([-1, 0, 2, 4], ctx)
    var a = indexed().filter[accepts]().map[guarded]().then(indexed().map[amount]())
    assert_equal(a.run(x).to_host(), [Int32(6), 3])
    assert_equal(a.run(empty_dyn[.int32, 1](0, ctx=ctx)).size(), 0)
    var b = indexed().filter[accepts]().map[fields]().then(indexed().map[add_fields]())
    assert_equal(b.run(x).to_host(), [Int32(5), 9])
    var y = Static[.int32, 1]([3], ctx)
    var zip = indexed().map[add_fields]().zip_with[shift](indexed[1]())
    var c = indexed().filter[accepts]().map[fields]().then(zip^)
    assert_equal(c.run(x, y).to_host(), [Int32(2)])
    var d = indexed().filter(Above(Int32(-2))).map[route]().then(indexed().map[decode]())
    assert_equal(d.run(x).to_host(), [Int32(0), 0, 1, 1])
    var first = indexed().map[fields]().first().run(x)
    assert_equal(first.value()[0], Int32(-1))
    var last = indexed().map[fields]().last().run(x)
    assert_equal(last.value()[1], Int32(5))
    var best = indexed().map[fields]().max_by(stage[key]()).run(x)
    assert_equal(best.value()[0], Int32(4))
    var (seen, (v, w)) = indexed().map[fields]().max_by(stage[key]()).run_resident(x)
    assert_equal(seen.to_host(), [Int32(1)])
    expect_values(v.to_host(), [Int32(4)])
    expect_values(w.to_host(), [Int32(5)])
    var (_, (p, q)) = indexed().map[fields]().last().run_resident(x)
    expect_values(q.to_host(), [Int32(5)])
    expect_values(p.to_host(), [Int32(4)])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (absent, _) = indexed().map[fields]().first().run_resident(empty)
    assert_equal(absent.to_host(), [Int32(0)])
    var (found, (success, value, err)) = indexed().map[route]().first().run_resident(x)
    assert_equal(found.to_host(), [Int32(1)])
    assert_equal(success.to_host(), [Int32(0)])
    assert_equal(err.to_host(), [Int32(-1)])
    assert_equal(value.to_host(), [Int64(0)])
    var hidden = indexed().filter[accepts]().map[guarded]().find(stage[has_value]()).run(x)
    assert_equal(hidden.value().value(), Int32(6))
    if ctx.api() != "metal" or Int(optimization_level) >= 3:
        var folded = indexed().map[amount]().fold_rows[total](1)
        var e = indexed().filter[accepts]().map[guarded]().then(folded^)
        assert_equal(e.run(x).to_host(), [Int32(9)])


def has_value(var x: Optional[Int32]) -> Bool:
    return Bool(x)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
