"""Check explicit snapshots, owned outputs and guard simplification on one stream."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import indexed, Above, subtract, square_root
from fp_gpu import Executor
from test_expression_host import offset_by, HostOffset


def add(var a: Int16, var b: Int32) -> Int32:
    return Int32(a) + b


def main() raises:
    var ctx = DeviceContext()
    var ex = Executor(ctx)
    var job = indexed().map[offset_by](Int32(2))
    for n in [1, 1031, 33, 1031]:
        var xs = List[Int16](length=n, fill=Int16(n))
        var input = ex.upload(xs)
        xs[0] = -1
        var y = ex.submit(job, input)
        ex.finish()
        var values = ex.read(y)
        assert_equal(len(values), n)
        for i in range(n):
            assert_equal(values[i], Int32(n + 2))
        assert_equal(job.run(xs)[0], 1)

    var data: List[Int32] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
    var values = ex.upload(data)
    var use_twice = indexed().slice(1, 11, 2).zip_with(
        indexed().slice(3, 12), subtract[.int32]()
    ).slice(1, 5, 2)
    var before = ex._store.traffic.copy()
    var result = ex.submit(use_twice, values)
    assert_equal(ex._store.traffic.uploaded, before.uploaded)
    assert_equal(ex._store.traffic.waits, before.waits)
    assert_equal(ex.read(result), [Int32(-1), 1])
    var ys: List[Int16] = [1, 2, 3]
    var x = ex.upload(ys)
    var mixed = indexed().zip_with[add](indexed[2]().slice(0, 4, 2))
    var repeated = indexed().zip_with[add](mixed^)
    var combined = ex.submit(repeated, x, values, values)
    assert_equal(ex.read(combined), repeated.run(ys, data, data))
    # Invalid binding happens before the stream can change state.
    var rejected = False
    try:
        _ = ex.submit(indexed().slice(0, 5), x)
    except:
        rejected = True
    assert_true(rejected and not ex._store.pending)

    var q = indexed().filter(Above(Int16(1))).map(HostOffset([Int32(4)]))
    var counted = ex.submit(q^.count(), x)
    assert_equal(ex.read(counted), 2)
    var nested = indexed().filter(Above(Int16(1))).map(HostOffset([Int32(4)])).filter(Above(Int32(6)))
    assert_equal(nested^.count().run(ys), 1)

    var fs = List[Float32](length=67, fill=-1)
    fs[0] = 9
    fs[66] = 4
    var roots = indexed().filter(Above(Float32(0))).map(square_root[.float32]())
    var floats = ex.upload(fs)
    var selected = ex.submit(roots, floats)
    assert_equal(ex.read(selected), [Float32(3), 2])
    var wide: List[Int64] = [Int64.min, 0, Int64.max]
    var longs = ex.upload(wide)
    var kept = ex.submit(indexed().filter(Above(Int64(0))), longs)
    assert_equal(ex.read(kept), [Int64.max])
