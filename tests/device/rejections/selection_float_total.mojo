# error: exact selection addition requires 8-, 16- or 32-bit integer outputs
from max.gpu.host import DeviceContext
from _fp_gpu.selection import Workspace
from test_selection_types import Rule, qualify


def main() raises:
    var ctx = DeviceContext()
    var inputs = ctx.enqueue_create_buffer[DType.int32](1)
    var work = Workspace[.total, .int32, .float32].allocate(ctx, 1)
    work.enqueue[Int32, Rule, qualify](ctx, inputs, Int32(0), 1)
