# error: DevicePassable
from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from fp.arrays import Expression
from fp.functions import as_unary
from fp_gpu import resident


def main() raises:
    var ctx = DeviceContext()
    var data = ctx.enqueue_create_buffer[.int16](1)
    var x = TileTensor(data, row_major(1)).as_imm()
    var xs: List[Int16] = [1]

    def host(var value: Int16) {ref xs} -> Int16:
        return xs[0] + value

    _ = Expression(resident(x)).map(as_unary(host))
