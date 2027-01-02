"""Check the native storage boundary on the input context."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from fp.numax import indexed
from fp.iteration import minimum, maximum
from fp.arrays import Above
from std.testing import assert_equal, assert_true
from segment_jobs import route


def keep(var x: Int32) -> Optional[Int32]:
    return Optional(x) if x <= 0 else Optional[Int32]()


def emit(var carry: Int32, var item: Int32) -> Tuple[Int32, Optional[Int32]]:
    return (carry + item, keep(item))


def check(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 4]([-1, 0, 3, 5], ctx)
    var (tag, value) = indexed().map[keep]().run(x)
    assert_equal(tag.to_host(), [Int32(1), 1, 0, 0])
    assert_equal(value.to_host(), [Int32(-1), 0, 0, 0])
    var (ok, a, b) = indexed().map[route]().run(x)
    assert_equal(ok.to_host(), [Int32(0), 0, 1, 1])
    assert_equal(a.to_host(), [Int64(0), 0, 3, 5])
    assert_equal(b.to_host(), [Int32(-1), 0, 0, 0])
    var dst = (ok^, a^, b^)
    var other = Static[.int32, 4]([2, -3, 0, 4], ctx)
    indexed().map[route]().run_into(dst, other)
    assert_equal(dst[0].to_host(), [Int32(1), 0, 0, 1])
    assert_equal(dst[1].to_host(), [Int64(2), 0, 0, 4])
    assert_equal(dst[2].to_host(), [Int32(0), -3, 0, 0])
    var out = (tag^, value^)
    indexed().map[keep]().run_into(out, other)
    assert_equal(out[0].to_host(), [Int32(0), 1, 1, 0])
    var short = (Static[.int32, 4]([8, 8, 8, 8], ctx), Static[.int64, 4](ctx), Static[.int32, 3](ctx))
    var rejected = False
    try:
        indexed().map[route]().run_into(short, x)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(short[0].to_host(), [Int32(8), 8, 8, 8])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (flags, good, errors) = indexed().map[route]().run(empty)
    assert_equal(flags.size() + good.size() + errors.size(), 0)
    from std.sys.compile import optimization_level
    if ctx.api() != "metal" or Int(optimization_level) >= 3:
        folds(ctx)
        var seeds = Static[.int32, 2]([4, 7], ctx)
        var (final, (valid, values)) = indexed().scan[emit](2).run(seeds, x)
        assert_equal(final.to_host(), [Int32(3), 15])
        assert_equal(valid.to_host(), [Int32(1), 1, 0, 0])
        assert_equal(values.to_host(), [Int32(-1), 0, 0, 0])


def bounds() -> type_of(minimum[Int32]() & maximum[Int32]()):
    return minimum[Int32]() & maximum[Int32]()


def folds(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [-1, 0, 3, 5]
    var x = Static[.int32, 4]([-1, 0, 3, 5], ctx)
    var job = indexed().filter(Above(Int32(-1))).fold[bounds]()
    var expected = job.run(xs)
    assert_equal(expected[0], Optional(Int32(0)))
    assert_equal(expected[1], Optional(Int32(5)))
    assert_equal(job.run(x), expected)
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(indexed().fold[minimum[Int32]]().run(empty), Optional[Int32]())
    var m = Static[.int32, 2, 2]([-1, 0, 3, 5], ctx)
    var (found, first) = indexed().filter(Above(Int32(-1))).first(axis=1).run(m)
    assert_equal(found.to_host(), [Int32(1), 1])
    assert_equal(first.to_host(), [Int32(0), 3])
    var (ok, last) = indexed().filter_map[keep]().last(axis=1).run(m)
    assert_equal(ok.to_host(), [Int32(1), 0])
    assert_equal(last.to_host(), [Int32(0), 0])
    var (valid, top) = indexed().first(axis=0).run(m)
    assert_equal(valid.to_host(), [Int32(1), 1])
    assert_equal(top.to_host(), [Int32(-1), 0])
    var ((_, lo), (_, hi)) = indexed().fold_rows[bounds](axis=0).run(m)
    assert_equal(lo.to_host(), [Int32(-1), 0])
    assert_equal(hi.to_host(), [Int32(3), 5])


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
