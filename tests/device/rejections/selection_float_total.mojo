# error: exact selection addition requires 8-, 16- or 32-bit integer outputs
from max.gpu.host import DeviceContext
from _fp_gpu.selection import Workspace
from fp_gpu import resident
from test_selection_types import Rule, qualify


def main() raises:
    var ctx = DeviceContext()
    var inputs = ctx.enqueue_create_buffer[DType.int32](1)
    var work = Workspace[.total, .int32, .float32].allocate(ctx, 1)
    var source_view = resident(inputs)
    work._enqueue_bound[type_of(source_view).B, Int32, Rule, qualify](ctx, source_view^._take(), Int32(0), 1)
