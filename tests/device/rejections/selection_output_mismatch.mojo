# error: comptime assert Self.op == .count or R.Output == Self.output_dtype
# error: @9 function instantiation failed
from max.gpu.host import DeviceContext
from _fp_gpu.selection import Workspace
from fp_gpu import resident
from test_selection_types import Rule, qualify


def main() raises:
    var ctx = DeviceContext()
    var inputs = ctx.enqueue_create_buffer[DType.int32](1)
    var work = Workspace[.compact, .int32].allocate(ctx, 1)
    var source_view = resident(inputs)
    work._enqueue_bound[type_of(source_view).B, Int32, Rule, qualify](ctx, source_view^._take(), Int32(0), 1)
