"""Native row storage and checked word extents shared by device executors."""

from layout import MutTileTensor, TensorLayout, row_major
from max.gpu.memory import AddressSpace
from layout.tensor_engine import TensorEngine
from std.collections import Array
from fp.arrays._terminals import _position
from fp._internal.levels import _MaxPositions


comptime _Rows[dtype: DType, o: MutOrigin = MutUnsafeUntrackedOrigin] = MutTileTensor[
    dtype, type_of(row_major(Int(1))), o
]


def _batch_fits(n: Int, batches: Int) -> Bool:
    # Check before flattening. The second launch dimension can index batches.
    return 1 <= batches <= 65535 and 0 <= n <= _MaxPositions // batches


@fieldwise_init
struct _RowRequirements(Copyable):
    var scratch: Int
    var answer: Int

    def fits(self, scratch: Int, answer: Int) -> Bool:
        return scratch >= self.scratch and answer >= self.answer


def _row_requirements[words: Int](rows: Int, answers: Int = 1) -> Optional[_RowRequirements]:
    comptime assert words > 0
    if not 0 <= rows <= Int.max // words or not 1 <= answers <= Int.max // words:
        return None
    # A root-only reduction still needs a valid native scratch descriptor.
    return Optional(_RowRequirements(max(1, rows * words), answers * words))


def _row_storage_fits[words: Int](
    rows: Int, scratch: Int, answer: Int, answers: Int = 1,
) -> Bool:
    var required = _row_requirements[words](rows, answers)
    return required and required.value().fits(scratch, answer)


@inline(.always)
def _read_row[dtype: DType, width: Int, o: MutOrigin](
    mut words: Array[Scalar[dtype], width], storage: _Rows[dtype, o], row: Int,
):
    # Native Array parameters retain the word and width evidence at this boundary.
    comptime assert storage.flat_rank == 1
    comptime for k in range(width):
        words[k] = storage[row * width + k]


@inline(.always)
def _write_row[dtype: DType, width: Int, L: TensorLayout, E: TensorEngine, space: AddressSpace, index: DType](
    words: Array[Scalar[dtype], width],
    storage: MutTileTensor[dtype, L, _, address_space=space, linear_idx_type=index, Engine=E], row: Int, step: Int = 1,
):
    comptime assert storage.flat_rank == 1
    comptime for k in range(width):
        storage[(row * width + k) * step] = words[k]
