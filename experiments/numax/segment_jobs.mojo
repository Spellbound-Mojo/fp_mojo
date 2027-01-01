"""Check stable partitions and variable-length consumers on the input context."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn, asarray
from fp.arrays import Above, stage
from fp.data import Result, Ok, Err
from fp.numax import indexed
from fp.iteration import sum
from std.utils.numerics import nan
from std.testing import assert_equal, assert_true


def segments(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 7]([4, 4, 2, 4, 5, 5, 5], ctx)
    var (keys, lengths) = indexed().run_lengths().run(x)
    assert_equal(keys.to_host(), [Int32(4), 2, 4, 5])
    assert_equal(lengths.to_host(), [Int64(2), 1, 1, 3])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (a, b) = indexed().run_lengths().run(empty)
    assert_equal(a.size() + b.size(), 0)
    var equal = empty_dyn[.int32, 1](1031, ctx=ctx)
    var (c, d) = indexed().run_lengths().run(equal)
    assert_equal(c.to_host(), [Int32(0)])
    assert_equal(d.to_host(), [Int64(1031)])


def digit(var x: Int32) -> Int32:
    return x // 10


def first_pair() -> type_of(sum[.int32, 1]().take(2)):
    return sum[.int32, 1]().take(2)


def label(var x: Int32) -> Float32:
    if x == 1:
        return -0.0
    if x == 2:
        return 0.0
    if x == 3:
        return nan[.float32]()
    return -0.5


def groups(ctx: DeviceContext.Unknown) raises:
    from coordinate_jobs import total
    from std.sys.compile import optimization_level
    var x = Static[.int32, 7]([41, 42, 23, 44, 55, 56, 57], ctx)
    var job = indexed().group_by[total](stage[digit]())
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        var refused = False
        try:
            _ = job.run(x)
        except:
            refused = True
        assert_true(refused)
        return
    var mixed = Static[.int32, 7]([1, 3, 4, 2, 5, 3, 6], ctx)
    var (floating, parts) = indexed().group_by[first_pair](stage[label]()).run(mixed)
    assert_equal(parts.to_host(), [Int32(3), 3, 9, 3])
    var names = floating.to_host()
    assert_equal(names[0], Float32(0))
    assert_equal(names[2], Float32(-0.5))
    assert_true(names[1] != names[1] and names[3] != names[3])
    var (keys, sums) = job.run(x)
    assert_equal(keys.to_host(), [Int32(4), 2, 5])
    assert_equal(sums.to_host(), [Int32(127), 23, 168])
    var (_, limited) = indexed().group_by[first_pair](stage[digit]()).run(x)
    assert_equal(limited.to_host(), [Int32(83), 23, 111])
    var many = List[Int32](length=1031, fill=Int32(10))
    many[0] = 23
    many[1024] = 25
    many[1030] = 27
    var (labels, first) = indexed().group_by[first_pair](stage[digit]()).run(asarray(Span(many), ctx))
    assert_equal(labels.to_host(), [Int32(2), 1])
    assert_equal(first.to_host(), [Int32(48), 20])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (a, b) = job.run(empty)
    assert_equal(a.size() + b.size(), 0)


def route(var x: Int32) -> Result[Int64, Int32]:
    if x > 0:
        return Ok(Int64(x))
    return Err(x)


def length(var n: Int32) -> Int32:
    return n


def emit(var n: Int32, var i: Int) -> Int64:
    return Int64(n) * 10 + Int64(i)


def expansion(ctx: DeviceContext.Unknown) raises:
    var job = indexed().flat_map[length, emit]()
    var x = Static[.int32, 7]([0, 2, 0, 0, 1, 3, 0], ctx)
    assert_equal(job.run(x).to_host(), [Int64(20), 21, 10, 30, 31, 32])
    assert_equal(job.run(empty_dyn[.int32, 1](0, ctx=ctx)).size(), 0)
    assert_equal(job.run(empty_dyn[.int32, 1](5, ctx=ctx)).size(), 0)
    var many = List[Int32](length=1031, fill=Int32(1))
    many[512] = 0
    many[1024] = 2
    var long = job.run(asarray(Span(many), ctx)).to_host()
    assert_equal(len(long), 1031)
    assert_equal(long[1023], 20)
    assert_equal(long[1024], 21)
    assert_equal(long[1030], 10)
    var invalid = Static[.int32, 2]([-1, 3], ctx)
    var huge = Static[.int32, 2]([Int32.max, 1], ctx)
    for i in range(2):
        var refused = False
        try:
            if i:
                _ = job.run(huge)
            else:
                _ = job.run(invalid)
        except:
            refused = True
        assert_true(refused)


def shapes(ctx: DeviceContext.Unknown) raises:
    from fp.arrays import add
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx)
    var tr = indexed().transpose().run(x)
    assert_equal(tr.dim_at(0), 3)
    assert_equal(tr.dim_at(1), 2)
    assert_equal(tr.to_host(), [Int32(1), 4, 2, 5, 3, 6])
    assert_equal(indexed().transpose().run(tr).to_host(), x.to_host())
    var cube = Static[.int32, 2, 1, 3]([1, 2, 3, 4, 5, 6], ctx)
    var cut = indexed().slice(1, 3, axis=2).run(cube)
    assert_equal(cut.to_host(), [Int32(2), 3, 5, 6])
    assert_equal(cut.dim_at(1), 1)
    assert_equal(indexed().map(add(Int32(1))).flatten().run(cut).to_host(), [Int32(3), 4, 6, 7])
    var rows = indexed().map(add(Int32(1))).slice(0, 1, axis=0).run(tr)
    assert_equal(rows.to_host(), [Int32(2), 5])
    var empty = indexed().slice(1, 1, axis=1).run(x)
    assert_equal(empty.dim_at(0), 2)
    assert_equal(empty.dim_at(1), 0)
    var refused = False
    try:
        _ = indexed().slice(0, 3, axis=0).run(x)
    except:
        refused = True
    assert_true(refused)


def check(ctx: DeviceContext.Unknown) raises:
    shapes(ctx)
    expansion(ctx)
    var x = Static[.int32, 4]([-1, 3, 0, 7], ctx)
    var (yes, no) = indexed().partition(Above(Int32(0))).run(x)
    assert_equal(yes.to_host(), [Int32(3), 7])
    assert_equal(no.to_host(), [Int32(-1), 0])
    var (ok, err) = indexed().partition_map[route]().run(x)
    assert_equal(ok.to_host(), [Int64(3), 7])
    assert_equal(err.to_host(), [Int32(-1), 0])
    groups(ctx)
    segments(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
