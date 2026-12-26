# error: comptime assert R.Input == Self.dtype and R.Output == Self.output_dtype
# error: @8 function instantiation failed
from max.gpu.host import DeviceContext
from _fp_gpu.selection import Workspace
from test_selection_types import Rule, qualify


def main() raises:
    var ctx = DeviceContext()
    var inputs = ctx.enqueue_create_buffer[DType.int32](1)
    var work = Workspace[.compact, .int32].allocate(ctx, 1)
    work.enqueue[Int32, Rule, qualify](ctx, inputs, Int32(0), 1)
