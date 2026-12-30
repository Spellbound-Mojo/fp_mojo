"""Host inputs never cause traffic, even alongside a pending device result."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import indexed, Above, add
from fp_gpu import Executor


def check[d: DType](mut ex: Executor) raises:
    comptime T = Scalar[d]
    var xs = List[T](length=260, fill=0)
    for i in range(257):
        xs[i+2] = T(i % 5)
    var job = indexed().slice(2, 259).map(add(T(1))).filter(Above(T(3))).map(add(T(2)))
    var x = ex.upload(xs)
    var snapshot = ex._store.traffic.copy()
    var submitted = ex.submit(job, x)
    var reference = job.run(Span(xs))
    assert_equal(len(reference), 102)
    assert_true(ex._store.pending)
    assert_equal(ex._store.traffic.downloaded, snapshot.downloaded)
    assert_equal(ex._store.traffic.uploaded, snapshot.uploaded)
    assert_equal(ex._store.traffic.waits, snapshot.waits)
    var values = ex.read(submitted)
    assert_equal(values, reference)
    for i in range(len(values)):
        assert_equal(values[i], T(6 + i % 2))


def main() raises:
    var ctx = DeviceContext()
    var ex = Executor(ctx)
    check[.int8](ex)
    check[.uint8](ex)
    check[.int16](ex)
    check[.uint16](ex)
    check[.int32](ex)
    check[.uint32](ex)
