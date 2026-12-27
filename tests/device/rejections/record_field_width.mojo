# error: packed fields require equal element widths
from _fp_gpu._batch import _BatchPair
from _fp_gpu._binding import _TensorBinding
from layout import TileTensor, row_major
from max.gpu.host import DeviceContext


def row(var a: Int16, var b: Int32) -> Int32:
    return Int32(a) + b


def main() raises:
    var ctx = DeviceContext()
    var a = ctx.enqueue_create_buffer[.int16](2)
    var b = ctx.enqueue_create_buffer[.int32](2)
    var x = TileTensor(a, row_major[2]()).as_imm()
    var y = TileTensor(b, row_major[2]()).as_imm()
    comptime L = _TensorBinding[.int16, type_of(row_major[2]()), type_of(x).origin]
    comptime R = _TensorBinding[.int32, type_of(row_major[2]()), type_of(y).origin]
    _ = _BatchPair[L, R, Int32, row].fields[True](x, y, 1)
