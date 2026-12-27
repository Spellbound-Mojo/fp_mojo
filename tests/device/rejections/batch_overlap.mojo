# error: output positions must have a positive stride
from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from _fp_gpu._materialize import _enqueue_into
from test_bound_sources import Generated


def main() raises:
    var ctx = DeviceContext()
    var output = ctx.enqueue_create_buffer[.int32](2)
    _enqueue_into[Generated, step=0](
        ctx, Generated.Args(0, 2), TileTensor(output, row_major[2]()), 2,
    )
