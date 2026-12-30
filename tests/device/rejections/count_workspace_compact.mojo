# error: compaction requires a compact workspace
from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from fp.arrays import Above, Compact, indexed
from fp_gpu import CountWorkspace, enqueue, resident
from test_expression_host import divide_into


def main() raises:
    var ctx = DeviceContext()
    var work = CountWorkspace[.int16].allocate(ctx, 2)
    var data = ctx.enqueue_create_buffer[.int16](2)
    var src = TileTensor(data, row_major(2)).as_imm()
    var job = indexed[0]().filter(Above[.int16](0)).map[divide_into](Int32(5))
    enqueue(ctx, job.bind(resident(src)), Compact(), work)
