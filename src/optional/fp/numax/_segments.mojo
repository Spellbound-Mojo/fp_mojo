"""Use native stable positions and the existing row consumer for variable ranges."""

from fp.arrays._terminals import _flag
from fp.callables._static import _ScalarFields
from fp.iteration._sources import _IndexedView
from numax.core import TensorLike, nonzero
from numax.core.tensor import Dynamic
from std.builtin.rebind import rebind_var, downcast
from ._binding import _tile
from ._placement import _execute, _on_host, _vector
from ._read import _dense
from ._selection import _check_size


@fieldwise_init
struct _Changes[V: _IndexedView & _ScalarFields](_IndexedView, _ScalarFields):
    comptime Element = Int32
    var keys: Self.V

    def __len__(self) -> Int:
        return len(self.keys)

    def _read(self, i: Int) -> Int32:
        comptime T = downcast[Self.V.Element, Equatable & Movable & Deinitable]
        return _flag(i == 0 or rebind_var[T](self.keys._read(i - 1)) != rebind_var[T](self.keys._read(i)))


def _starts[X: TensorLike, //, gpu: Bool](keys: X) raises -> Dynamic[.int64, 1]:
    _check_size(keys.size())
    var flags = rebind_var[Dynamic[.int32, 1]](_dense[gpu](keys.context(), _Changes(_tile(keys))))
    return nonzero[gpu=gpu](flags)


@fieldwise_init
struct _Runs[K: _IndexedView & _ScalarFields, I: _IndexedView & _ScalarFields](
    _IndexedView, _ScalarFields,
):
    comptime Element = Tuple[Self.K.Element, Int64]
    var keys: Self.K
    var starts: Self.I

    def __len__(self) -> Int:
        return len(self.starts)

    def start(self, i: Int) -> Int:
        return Int(rebind_var[Int64](self.starts._read(i))) if i < len(self) else len(self.keys)

    def _read(self, i: Int) -> Self.Element:
        var first = self.start(i)
        return (self.keys._read(first), Int64(self.start(i + 1) - first))


comptime _SegmentResult[d: DType, result: DType] = Tuple[Dynamic[d, 1], Dynamic[result, 1]]


def _runs[X: TensorLike](keys: X) raises -> _SegmentResult[X.dtype, .int64]:
    _vector[False](keys)

    def launch[gpu: Bool]() raises {imm} -> _SegmentResult[X.dtype, .int64]:
        var starts = _starts[gpu](keys)
        var runs = _Runs(_tile(keys), _tile(starts))
        return rebind_var[_SegmentResult[X.dtype, .int64]](_dense[gpu](keys.context(), runs))

    return _execute(_on_host(keys), launch)
