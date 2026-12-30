# error: packed fields require equal element widths
from test_record_fields import _PackedFields
from layout import TileTensor, row_major
from max.gpu.host import DeviceContext


def main() raises:
    var ctx = DeviceContext()
    var a = ctx.enqueue_create_buffer[.int16](2)
    var x = TileTensor(a, row_major[2]()).as_imm()
    comptime Packed = _PackedFields[.int16, .int32, type_of(row_major[2]()), type_of(x).origin]
    _ = Packed.fields(x, 1)
