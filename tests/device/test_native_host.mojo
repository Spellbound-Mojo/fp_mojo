"""Use native MAX host storage and check capture admission without an accelerator."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal
from fp.arrays import indexed, add, slot, Dense, run
from fp_gpu import Executor
from fp.arrays._execution import _Write
from test_expression_host import HostOffset


def main() raises:
    var ctx = DeviceContext.cpu()
    assert_equal(String(ctx.api()), String("cpu"))
    var source = ctx.enqueue_create_host_buffer[.int16](4)
    ctx.synchronize()
    for i in range(4):
        source[i] = Int16(i)
    var offset = slot[0]().map(HostOffset([Int32(9)]))
    comptime DevicePlan = type_of(slot[0]().map(add(Int16(5))))
    comptime assert not Executor._Admits[type_of(offset).N, _Write[.int32]]
    comptime assert Executor._Admits[DevicePlan.N, _Write[.int16]]
    var output = List[Int32](length=4, fill=0)
    var host = offset.bind(indexed(source.as_span()))
    run(host, Dense(), output)
    assert_equal(output[3], 12)
