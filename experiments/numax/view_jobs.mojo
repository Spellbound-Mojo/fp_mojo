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


def accepts(var x: Int32) -> Bool:
    return x > 0


def columns(ctx: DeviceContext.Unknown) raises:
    from coordinate_jobs import shift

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
    # The columns form one item. Only the independent operand may be shorter.
    var zipped = indexed().zip_with[shift](pair^)
    assert_equal(zipped.run(positive, a, b).to_host(), [Int32(13), 3])
    var (none, empty) = indexed().filter(Above(Int32(5))).map[keep]().run(x)
    assert_equal(read.run(none, empty).size(), 0)
    var (missing, payload) = indexed().filter[accepts]().map[guarded]().run(empty)
    assert_equal(missing.size() + payload.size(), 0)
    var tail = indexed().filter[accepts]().then(indexed().take(1))
    assert_equal(tail.run(empty).size(), 0)
    if ctx.api() != "metal" or Int(optimization_level) >= 1:
        assert_equal(indexed().filter[accepts]().map[route]().count().run(x), 2)
    var out = Static[.int32, 4]([8, 8, 8, 8], ctx)
    var rejected = False
    try:
        read.run_into(out, a, positive)
    except e:
        rejected = "equal lengths" in String(e)
    assert_true(rejected)
    assert_equal(out.to_host(), [Int32(8), 8, 8, 8])
    read.run_into(out, a, b)
    assert_equal(out.to_host(), [Int32(-2), 0, 42, 42])
    from layout import TileTensor
    from layout.layout import Layout
    from std.utils.coord import Coord
    from numax.core import TensorView
    var stride = Layout(Coord(2), Coord(2))
    var tags = TensorView(TileTensor(a.tile().unsafe_ptr(), stride), ctx)
    var raw = TensorView(TileTensor(b.tile().unsafe_ptr(), stride), ctx)
    assert_equal(read.run(tags, raw).to_host(), [Int32(-2), 42])
    var matrix = Static[.int32, 2, 2]([-2, 0, 1, 3], ctx)
    var (ma, mb) = indexed().map[keep]().run(matrix)
    if ctx.api() != "metal" or Int(optimization_level) >= 1:
        var sizes = indexed().filter[accepts]().map[route]().count(axis=0)
        assert_equal(sizes.run(matrix).to_host(), [Int32(1), 1])
    assert_equal(read.run(ma, mb).to_host(), read.run(a, b).to_host())
    rejected = False
    try:
        _ = read.run(ma, Static[.int32, 1, 4](ctx))
    except e:
        rejected = "equal tensor shapes" in String(e)
    assert_true(rejected)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    var matrix_seeds = (Static[.int32, 2]([1, 0], ctx), Static[.int32, 2]([4, 9], ctx))
    var (totals, _) = indexed().scan[advance_opt](axis=1).run(matrix_seeds, matrix)
    assert_equal(totals[1].to_host(), [Int32(2), 4])
    var (seeds, result) = indexed().scan[advance_opt](4).run((a^, b^), x)
    assert_equal(seeds[1].to_host(), [Int32(-4), 0, 1, 3])
    assert_equal(result.to_host(), [Int32(-4), 0, 1, 3])
    var (_, again) = indexed().scan[advance_opt](4).run(seeds, x)
    assert_equal(again.to_host(), [Int32(-6), 0, 2, 6])
    var selected = indexed().filter[accepts]().then(indexed().scan[advance_opt](2))
    var (_, partial) = selected.run(matrix_seeds, x)
    assert_equal(partial.to_host(), [Int32(5), 3])
    var job = indexed().scan[advance_result](4)
    var (states, _) = job.run((ok^, p^, m^), x)
    assert_equal(states[0].to_host(), [Int32(0), 1, 1, 1])
    assert_equal(states[1].to_host(), [Int64(0), 0, 1, 3])
    assert_equal(states[2].to_host(), [Int32(-2), 0, 0, 0])
    var (unchanged, _) = job.run(states, empty_dyn[.int32, 1](0, ctx=ctx))
    assert_equal(unchanged[2].to_host(), states[2].to_host())


def large(var x: Int32) -> Bool:
    return x >= 3


def packed_rows(ctx: DeviceContext.Unknown) raises:
    from ordered import Add, Ordered
    from coordinate_jobs import advance, shift, adjust, total
    from structured_jobs import emit

    var m = Static[.int32, 3, 3]([1, 0, 3, 0, 0, 0, 4, 5, 6], ctx)
    var job = indexed().filter(Above(Int32(0))).compact(axis=1)
    var a = job.run(m)
    # The temporary owner expires before either field of the map is read.
    var mapped = job.run(m).map[adjust]()
    assert_equal(mapped.values().to_host(), [Int64(2), 4, 5, 6, 7])
    assert_equal(mapped.ends().to_host(), [Int32(2), 2, 5])
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        var refused = False
        try:
            _ = a.prefix[Add]()
        except e:
            refused = "-O3" in String(e)
        assert_true(refused)
        return

    var other = job.run(Static[.int32, 3, 3]([2, 3, 0, 0, 0, 0, 4, 3, 9], ctx))
    var zipped = a.zip_with[shift](other)
    assert_equal(zipped.fold[total]().to_host(), [Int32(-1), 0, -1])
    var different = job.run(Static[.int32, 3, 3]([1, 0, 0, 0, 2, 0, 4, 5, 6], ctx))
    var rejected = False
    try:
        _ = a.zip_with[shift](different)
    except e:
        rejected = "boundaries" in String(e)
    assert_true(rejected)
    var (flags, hit) = a.find[large]()
    assert_equal(flags.to_host(), [Int32(1), 0, 1])
    assert_equal(hit.to_host(), [Int32(3), 0, 4])
    var (sums, y) = a.prefix[Add]()
    assert_equal(sums.to_host(), [Int32(4), 0, 15])
    assert_equal(y.to_host(), [Int32(1), 4, 4, 9, 15])
    var (first, suffix) = a.prefix[Ordered, True, True]()
    assert_equal(first.to_host(), [Int32(1), 0, 4])
    assert_equal(suffix.to_host(), [Int32(3), 0, 5, 6, 0])
    var seeds = Static[.int32, 3]([4, 7, 15], ctx)
    var (final, z) = a.scan[advance, True](seeds)
    assert_equal(z.to_host(), [Int32(7), 4, 26, 21, 15])
    assert_equal(final.to_host(), [Int32(8), 7, 30])
    var (_, (present, _)) = a.scan[emit](seeds)
    assert_equal(present.to_host(), [Int32(0), 0, 0, 0, 0])
    rejected = False
    try:
        _ = a.scan[advance](Static[.int32, 2](ctx))
    except e:
        rejected = "one seed" in String(e)
    assert_true(rejected)

    var zero = job.run(empty_dyn[.int32, 2](3, 0, ctx=ctx))
    var (same, blank) = zero.scan[advance](seeds)
    assert_equal(same.to_host(), seeds.to_host())
    assert_equal(blank.size(), 0)
    var none = job.run(empty_dyn[.int32, 2](0, 3, ctx=ctx))
    assert_equal(none.prefix[Add]()[0].size(), 0)
    # A caller can retain a tensor alias. Validate before parallel writes.
    for i in range(2):
        var changed = job.run(m)
        changed.ends()[i + 1] = 1
        rejected = False
        try:
            _ = changed.prefix[Add]()
        except e:
            rejected = "boundaries" in String(e)
        assert_true(rejected)


def coordinates(ctx: DeviceContext.Unknown) raises:
    from composed_jobs import label
    from coordinate_jobs import adjust, total, shift
    from ordered import Add
    from layout import TileTensor
    from layout.layout import Layout
    from std.utils.coord import Coord
    from numax.core import TensorView

    var level = Int(optimization_level) if ctx.api() == "metal" else 3
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx)
    var v = Static[.int32, 5]([1, 2, 3, 4, 5], ctx)
    var middle = indexed().slice(1, 4).reverse(axis=0).map[adjust]()
    assert_equal(middle.run(v).to_host(), [Int64(5), 4, 3])
    var b = indexed().transpose().reverse(axis=1).slice(1, 3, axis=0)
    assert_equal(b.run(x).to_host(), [Int32(5), 2, 6, 3])
    if level >= 3:
        assert_equal(b^.fold_rows[total]().run(x).to_host(), [Int32(7), 9])
    if level >= 1:
        var a = indexed().reverse(axis=1).map[adjust]().sum(axis=0).run(x)
        assert_equal(a.to_host(), [Int64(11), 9, 7])
    var c = indexed().transpose().map_with_index[label]().flatten().run(x)
    assert_equal(c.to_host(), [Int32(1), 14, 22, 35, 43, 56])
    var numbered = indexed().transpose().map_with_index[label]().transpose()
    assert_equal(numbered.run(x).to_host(), [Int32(1), 22, 43, 14, 35, 56])
    var (t, y) = indexed().transpose().prefix[Add]().run(x)
    assert_equal(t.to_host(), [Int32(5), 7, 9])
    assert_equal(y.to_host(), [Int32(1), 5, 2, 7, 3, 9])
    var sums = indexed().slice(1, 3, axis=1).transpose().combine_all[Add](axis=1)
    assert_equal(sums.run(x).to_host(), [Int32(7), 9])
    var empty = indexed().transpose().slice(2, 2, axis=0).reverse(axis=1)
    assert_equal(empty.run(x).dim_at(0), 0)
    assert_equal(empty^.sum(axis=0).run(x).to_host(), [Int32(0), 0])
    var rejected = False
    try:
        _ = indexed().transpose().slice(0, 3, axis=1).run(x)
    except e:
        rejected = "slice" in String(e)
    assert_true(rejected)
    var view = TensorView(TileTensor(x.tile().unsafe_ptr(), Layout(Coord(2, 2), Coord(3, 1))), ctx)
    assert_equal(indexed().map[adjust]().run(view).to_host(), [Int64(2), 3, 5, 6])
    assert_equal(indexed().reverse(axis=0).slice(1, 2, axis=1).run(view).to_host(), [Int32(5), 2])
    if level >= 3:
        assert_equal(indexed().fold_rows[total]().run(view).to_host(), [Int32(3), 9])
    if level >= 1:
        assert_equal(indexed().sum(axis=0).run(view).to_host(), [Int32(5), 7])
    var sub = indexed().zip_with[shift](indexed[1]().broadcast(axis=1))
    assert_equal(sub.run(x, Static[.int32, 1]([2], ctx)).to_host(), [Int32(-1), 0, 1, 2, 3, 4])
    var offset = Static[.int32, 2, 1]([1, 4], ctx)
    assert_equal(sub.run(x, offset).to_host(), [Int32(0), 1, 2, 0, 1, 2])
    var cube = Static[.int32, 2, 2, 2]([1, 2, 3, 4, 5, 6, 7, 8], ctx)
    var row = Static[.int32, 1, 2]([1, 2], ctx)
    var expected: List[Int32] = [0, 0, 2, 2, 4, 4, 6, 6]
    assert_equal(sub.run(cube, row).to_host(), expected)
    var high = Static[.int32, 1, 1, 2]([1, 2], ctx)
    assert_equal(sub.run(cube, high).to_host(), expected)
    var inverse = indexed().permute(2, 0, 1).reverse(axis=0).reverse(axis=0).permute(1, 2, 0)
    assert_equal(inverse.run(cube).to_host(), cube.to_host())
    rejected = False
    try:
        _ = sub.run(x, row)
    except e:
        rejected = "retained" in String(e)
    assert_true(rejected)


def check(ctx: DeviceContext.Unknown) raises:
    columns(ctx)
    packed_rows(ctx)
    coordinates(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
