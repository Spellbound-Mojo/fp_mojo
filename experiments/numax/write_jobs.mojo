"""Validate whole destinations before writing even the first column."""

from fp.numax import indexed
from fp.arrays import stage, add
from ordered import Add
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from numax.core import TensorView
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from column_jobs import fields
from segment_jobs import route
from view_jobs import accepts, guarded
from range_jobs import Both, large, parity
from fp.iteration import minimum
from structured_jobs import routed
from coordinate_jobs import total, advance


def twice() -> type_of(total() & total()):
    return total() & total()


def widen(var x: Int32) -> Int64:
    return Int64(x)


def check(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 4]([0, 2, -1, 3], ctx)
    var fill = Static[.int32, 4]([7, 7, 7, 7], ctx)
    var pair = (fill.copy(), fill.copy())
    var selected = indexed().filter[accepts]().map[fields]()
    var remaining = indexed().filter[large]().map[parity]()
    assert_equal(selected^.then(remaining^).run(x).to_host(), [Int32(1)])
    if ctx.api() != "metal" or Int(optimization_level) >= 1:
        var counted = indexed().filter[accepts]().map[fields]()
        assert_equal(counted^.then(indexed().filter[large]().count()).run(x), 1)
    var accepted = indexed().filter[accepts]().map[guarded]()
    assert_equal(accepted.run_into(pair, x), 2)
    assert_equal(pair[0].to_host(), [Int32(1), 1, 7, 7])
    assert_equal(pair[1].to_host(), [Int32(6), 4, 7, 7])
    assert_equal(accepted.run_into(pair, empty_dyn[.int32, 1](0, ctx=ctx)), 0)
    var triple = (fill.copy(), Static[.int64, 4]([7, 7, 7, 7], ctx), fill.copy())
    assert_equal(indexed().filter[accepts]().map[route]().run_into(triple, x), 2)
    assert_equal(triple[1].to_host(), [Int64(2), 3, 7, 7])
    assert_equal(triple[2].to_host(), [Int32(0), 0, 7, 7])
    var short = (fill.copy(), Static[.int64, 4](ctx), Static[.int32, 3](ctx))
    var rejected = False
    try:
        _ = indexed().filter[accepts]().map[route]().run_into(short, x)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(short[0].to_host(), fill.to_host())
    var branches = (Static[.int64, 4](ctx), fill.copy())
    indexed().fork[True](stage[widen](), add(Int32(1))).run_into(branches, x)
    assert_equal(branches[0].to_host(), [Int64(0), 2, -1, 3])
    assert_equal(branches[1].to_host(), [Int32(1), 3, 0, 4])
    var alias = (TensorView(fill.tile(), ctx), TensorView(fill.tile(), ctx))
    rejected = False
    try:
        indexed().fork(add(Int32(1)), add(Int32(3))).run_into(alias, x)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(fill.to_host(), [Int32(7), 7, 7, 7])
    var out = (Static[.int32, 1](ctx), Static[.int32, 1](ctx))
    var job = indexed().map[fields]().combine_all[Both]()
    job.run_into(out, x)
    assert_equal(out[0].to_host(), [Int32(4)])
    assert_equal(out[1].to_host(), [Int32(8)])
    var extra = (Static[.int32, 1]([7], ctx), fill.copy())
    rejected = False
    try:
        job.run_into(extra, x)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(extra[0].to_host(), [Int32(7)])
    var pref = (fill.copy(), fill.copy())
    indexed().prefix[Add, True, True](2).run_into(pref, x)
    assert_equal(pref[0].to_host(), [Int32(2), 2, 7, 7])
    assert_equal(pref[1].to_host(), [Int32(2), 0, 3, 0])
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    indexed().fold_rows[routed](2).run_into(triple, x)
    assert_equal(triple[0].to_host(), [Int32(1), 1, 7, 7])
    assert_equal(triple[1].to_host(), [Int64(2), 2, 7, 7])
    indexed().fold_rows[minimum[Int32]](2).run_into(pair, x)
    assert_equal(pair[0].to_host(), [Int32(1), 1, 7, 7])
    assert_equal(pair[1].to_host(), [Int32(0), -1, 7, 7])
    var seeds = Static[.int32, 2]([10, 20], ctx)
    var scan = indexed().scan[advance, True](2)
    scan.run_into(pref, seeds, x)
    assert_equal(pref[0].to_host(), [Int32(12), 22, 7, 7])
    assert_equal(pref[1].to_host(), [Int32(12), 10, 23, 20])
    var m = Static[.int32, 3, 2]([1, 2, 3, 4, 5, 6], ctx)
    var out_matrix = (fill.copy(), Static[.int32, 2, 3](ctx))
    indexed().transpose().scan[advance](axis=1).run_into(out_matrix, seeds, m)
    assert_equal(out_matrix[0].to_host(), [Int32(19), 32, 7, 7])
    assert_equal(out_matrix[1].to_host(), [Int32(10), 11, 14, 20, 22, 26])
    var overlap = (fill.copy(), TensorView(seeds.tile(), ctx))
    rejected = False
    try:
        scan.run_into(overlap, TensorView(seeds.tile(), ctx), x)
    except e:
        rejected = "disjoint" in String(e)
    assert_true(rejected)
    assert_equal(overlap[0].to_host(), fill.to_host())
    assert_equal(seeds.to_host(), [Int32(10), 20])
    scan.run_into(pref, seeds, empty_dyn[.int32, 1](0, ctx=ctx))
    assert_equal(pref[0].to_host(), [Int32(10), 20, 7, 7])
    assert_equal(pref[1].to_host(), [Int32(12), 10, 23, 20])
    indexed().fold_rows[twice](2).run_into(pair, x)
    assert_equal(pair[0].to_host(), [Int32(2), 2, 7, 7])
    assert_equal(pair[1].to_host(), pair[0].to_host())


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
