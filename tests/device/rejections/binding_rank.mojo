# error: comptime assert args.flat_rank == 1
from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from _fp_gpu._binding import _TensorBinding


def main() raises:
    var ctx = DeviceContext()
    var input = ctx.enqueue_create_buffer[.float32](6)
    var layout = row_major[2, 3]()
    var values = TileTensor(input, layout).as_imm()
    comptime Tensor = _TensorBinding[.float32, type_of(layout), type_of(values).origin]
    Tensor.validate(values, 6)
