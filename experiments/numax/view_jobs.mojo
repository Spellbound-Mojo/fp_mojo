"""Check column and coordinate compositions with actual device inputs."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from fp.arrays import Above
from fp.data import Result, Ok
from fp.numax import indexed
from structured_jobs import keep
from segment_jobs import route
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level


def amount(var x: Optional[Int32]) -> Int32:
    return x.value() if x else 42


def add_fields(var item: Tuple[Int32, Int32]) -> Int32:
    return item[0] + item[1]


def guarded(var x: Int32) -> Optional[Int32]:
    return Optional(12 // x)


def advance_opt(var c: Optional[Int32], var x: Int32) -> Tuple[Optional[Int32], Int32]:
    var v = x
    if c:
        v += c.take()
    return (Optional(v), v)


def advance_result(var c: Result[Int64, Int32], var x: Int32) -> Tuple[Result[Int64, Int32], Int32]:
    if x < 0:
        return (c^, x)
    return (Ok(Int64(x)), x)


def columns(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 4]([-2, 0, 1, 3], ctx)
    var (a, b) = indexed().map[keep]().run(x)
    var read = indexed().columns[Optional[Int32]]().map[amount]()
    assert_equal(read.run(a, b).to_host(), [Int32(-2), 0, 42, 42])
    var pair = indexed[1]().columns[Tuple[Int32, Int32]]().map[add_fields]()
    assert_equal(pair.run(x, a, b).to_host(), [Int32(-1), 1, 0, 0])
    var (ok, p, m) = indexed().filter(Above(Int32(-3))).map[route]().run(x)
    var (flags, v, err) = indexed().columns[Result[Int64, Int32]]().run(ok, p, m)
    assert_equal(flags.to_host(), [Int32(0), 0, 1, 1])
    assert_equal(v.to_host(), [Int64(0), 0, 1, 3])
    assert_equal(err.to_host(), [Int32(-2), 0, 0, 0])
    var (valid, positive) = indexed().filter(Above(Int32(0))).map[guarded]().run(x)
    assert_equal(positive.to_host(), [Int32(12), 4])
    assert_equal(valid.to_host(), [Int32(1), 1])
    var (none, empty) = indexed().filter(Above(Int32(5))).map[keep]().run(x)
    assert_equal(read.run(none, empty).size(), 0)
    var rejected = False
    try:
        _ = read.run(a, positive)
    except e:
        rejected = "equal lengths" in String(e)
    assert_true(rejected)
    var matrix = Static[.int32, 2, 2]([-2, 0, 1, 3], ctx)
    var (ma, mb) = indexed().map[keep]().run(matrix)
    assert_equal(read.run(ma, mb).to_host(), read.run(a, b).to_host())
    rejected = False
    try:
        _ = read.run(ma, Static[.int32, 1, 4](ctx))
    except e:
        rejected = "equal tensor shapes" in String(e)
    assert_true(rejected)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    var (seeds, result) = indexed().scan[advance_opt](4).run((a^, b^), x)
    assert_equal(seeds[1].to_host(), [Int32(-4), 0, 1, 3])
    assert_equal(result.to_host(), [Int32(-4), 0, 1, 3])
    var (_, again) = indexed().scan[advance_opt](4).run(seeds, x)
    assert_equal(again.to_host(), [Int32(-6), 0, 2, 6])
    var job = indexed().scan[advance_result](4)
    var (states, _) = job.run((ok^, p^, m^), x)
    assert_equal(states[0].to_host(), [Int32(0), 1, 1, 1])
    assert_equal(states[1].to_host(), [Int64(0), 0, 1, 3])
    assert_equal(states[2].to_host(), [Int32(-2), 0, 0, 0])
    var (unchanged, _) = job.run(states, empty_dyn[.int32, 1](0, ctx=ctx))
    assert_equal(unchanged[2].to_host(), states[2].to_host())


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        columns(Static[.int32, 1](gpu).context())
    else:
        columns(Static[.int32, 1]().context())
