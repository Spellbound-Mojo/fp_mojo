"""Use native MAX host storage and check queue rejection without an accelerator."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp_gpu.terminals import _require_device
from fp.arrays import indexed, slot, Dense, run
from test_expression_host import HostOffset


def main() raises:
    var ctx = DeviceContext.cpu()
    assert_equal(String(ctx.api()), String("cpu"))
    var rejected = False
    try:
        _require_device(ctx)
    except error:
        rejected = "accelerator" in String(error)
    assert_true(rejected)
    var source = ctx.enqueue_create_host_buffer[.int16](4)
    ctx.synchronize()
    for i in range(4):
        source[i] = Int16(i)
    var offset = slot[0]().map(HostOffset([Int32(9)]))
    var output = List[Int32](length=4, fill=0)
    var host = offset.bind(indexed(source.as_span()))
    run(host, Dense(), output)
    assert_equal(output[3], 12)
