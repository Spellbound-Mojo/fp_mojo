# error: comptime assert B.View.Element == C.Value and dtype == C.Word and C.Size > 0
# error: @10 function instantiation failed
from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from fp.arrays import Dense, Expression
from fp_gpu import ScalarWords, enqueue, resident
from test_pure_host import Local


def main() raises:
    var ctx = DeviceContext()
    var data = ctx.enqueue_create_buffer[.int32](1)
    var out = ctx.enqueue_create_buffer[.int32](4)
    var job = Expression(resident(TileTensor(data, row_major(1)).as_imm())).map(Local(3))
    enqueue[ScalarWords[.int32]](ctx, job, Dense(), TileTensor(out, row_major(4)))
