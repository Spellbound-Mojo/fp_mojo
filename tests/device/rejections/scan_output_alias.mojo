# error: aliasing values passed mutably to 'final' argument and passed mutably to 'output' argument
from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from support.recurrence import enqueue


def main() raises:
    var ctx = DeviceContext()
    var x = ctx.enqueue_create_buffer[.int32](4)
    var y = ctx.enqueue_create_buffer[.int32](4)
    var src = TileTensor(x, row_major(Int(4))).as_imm()
    var dst = TileTensor(y, row_major(Int(4)))
    enqueue[False](ctx, src, src, src, dst, dst, 4, 1)
