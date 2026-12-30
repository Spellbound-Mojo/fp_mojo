"""Resident calculations use the original inputs until an explicit read."""

from std.testing import assert_equal
from max.gpu.host import DeviceContext
from fp.arrays import indexed, Above, convert, add, multiply, subtract, positive_quotient
from fp_gpu import Executor
from test_expression_host import divide_into, keep_divisor


def main() raises:
    var ctx = DeviceContext()
    var ex = Executor(ctx)
    var job = indexed().filter(Above(Int16(0))).map[divide_into](Int32(60))
    for hits in [0, 2, 4]:
        var items = List[Int16](length=4, fill=0)
        for i in range(hits):
            items[i] = Int16(i+1)
        var before = ex._store.traffic.copy()
        var data = ex.upload(items)
        var result = ex.submit(job, data)
        var kept = ex.read(result)
        assert_equal(len(kept), hits)
        for i in range(len(kept)):
            assert_equal(kept[i], Int32(60 // (i+1)))
        assert_equal(ex._store.traffic.uploaded - before.uploaded, 2*len(items))
        assert_equal(ex._store.traffic.downloaded - before.downloaded, 8 + 4*hits)
        assert_equal(ex._store.traffic.waits - before.waits, 1 + Int(hits > 0))

    var xs: List[Int16] = [0, 2, 0, 3, 4]
    var offsets: List[Int32] = [1, 0, 4, 1]
    var left = ex.upload(xs)
    var right = ex.upload(offsets)
    var arithmetic = indexed().map(convert[.int16, .int32]()).map(multiply(Int32(2))).map(
        subtract(Int32(4))
    ).zip_with(indexed[1](), add[.int32]()).map(positive_quotient(Int32(60)))
    var answer = ex.submit(arithmetic, left, right)
    assert_equal(ex.read(answer), [Int32(0), 0, 0, 20])
    var guarded = indexed().filter(Above(Int16(0))).filter[keep_divisor]().map[divide_into](
        Int32(60)
    ).filter(Above(Int32(16))).map(add(Int32(1)))
    var output = ex.submit(guarded, left)
    var count = ex.submit(guarded^.count(), left)
    assert_equal(ex.read(count), 1)
    assert_equal(ex.read(output), [Int32(21)])
