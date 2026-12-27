"""Derive record axes from immutable native descriptors before batching."""

from layout import TensorLayout
from layout.tensor_engine import DefaultEngine, TensorEngine
from std.sys.info import align_of, size_of
from ._binding import _DeviceBinding, _TensorBinding
from ._batch import _Axis, _OnAxis, _ProductBinding


comptime _Fields[L: _DeviceBinding, R: _DeviceBinding] = _ProductBinding[
    _OnAxis[L], _OnAxis[R]
]


trait _RecordLayout:
    """Map physical storage onto two logical fields in declaration order."""

    comptime Left: _DeviceBinding
    comptime Right: _DeviceBinding
    comptime Storage: Copyable & Deinitable

    @staticmethod
    def fields(
        var storage: Self.Storage, n: Int, start: Int = 0,
    ) raises -> _Fields[Self.Left, Self.Right].Args:
        ...


comptime _RecordBinding[F: _RecordLayout] = _Fields[F.Left, F.Right]


def _record_args[L: _DeviceBinding, R: _DeviceBinding, step: Int](
    var left: L.Args, var right: R.Args, n: Int, start: Int,
) raises -> _Fields[L, R].Args:
    """Offsets are in storage elements. Extent checks stay with each axis."""
    comptime assert step == 1 or step == 2
    if start < 0 or start % step != 0 or not 0 <= n <= (Int(Int32.max) - start) // step:
        raise Error("invalid record offset or count")
    var stop = Int32(start + n * step)
    var second = Int32(start + Int(step == 2 and n > 0))
    return _Fields[L, R].Args(
        _OnAxis[L].Args(left^, _Axis(Int32(start), stop, Int32(step))),
        _OnAxis[R].Args(right^, _Axis(second, stop, Int32(step))),
    )


struct _Columns[L: _DeviceBinding, R: _DeviceBinding](_RecordLayout):
    """Each column retains its own element type, origin and extent."""
    comptime Left = Self.L
    comptime Right = Self.R
    comptime Storage = Tuple[Self.Left.Args, Self.Right.Args]

    @staticmethod
    def fields(
        var storage: Self.Storage, n: Int, start: Int = 0,
    ) raises -> _Fields[Self.Left, Self.Right].Args:
        var (left, right) = storage^
        return _record_args[Self.Left, Self.Right, 1](left^, right^, n, start)


struct _PackedFields[
    first: DType, second: DType, L: TensorLayout, origin: ImmOrigin,
    E: TensorEngine = DefaultEngine[element_width=1],
](_RecordLayout):
    """Both fields borrow the same native tensor of unpadded records."""
    comptime Left = _TensorBinding[Self.first, Self.L, Self.origin, Self.E]
    comptime Right = _TensorBinding[Self.second, Self.L, Self.origin, Self.E]
    comptime Storage = Self.Left.Args

    @staticmethod
    def fields(
        var storage: Self.Storage, n: Int, start: Int = 0,
    ) raises -> _Fields[Self.Left, Self.Right].Args:
        comptime assert size_of[Scalar[Self.first]]() == size_of[Scalar[Self.second]](), (
            "packed fields require equal element widths"
        )
        comptime assert align_of[Scalar[Self.first]]() >= align_of[Scalar[Self.second]](), (
            "packed fields require compatible alignment"
        )
        return _record_args[Self.Left, Self.Right, 2](
            storage, storage.bitcast[Self.second](), n, start,
        )
