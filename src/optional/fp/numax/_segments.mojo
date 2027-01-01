"""Use native stable positions and the existing row consumer for variable ranges."""

from fp.arrays._terminals import _flag, _FoldRows
from fp.callables._static import _ScalarFields
from fp.iteration._sources import _IndexedView
from fp.iteration._properties import _ScalarDType
from fp.iteration.consumers import Fold
from numax.core import TensorLike, nonzero, argsort
from numax.core.tensor import Dynamic
from std.builtin.rebind import rebind_var, downcast
from ._binding import _tile
from ._placement import _Context, _execute, _on_host, _vector, _MetalBelow
from ._read import _dense
from ._selection import _check_size
from fp.iteration._views import _Reindexed


@fieldwise_init
struct _Changes[V: _IndexedView & _ScalarFields](_IndexedView, _ScalarFields):
    comptime Element = Int32
    var keys: Self.V

    def __len__(self) -> Int:
        return len(self.keys)

    def _read(self, i: Int) -> Int32:
        comptime T = downcast[Self.V.Element, Equatable & Movable & Deinitable]
        return _flag(i == 0 or rebind_var[T](self.keys._read(i - 1)) != rebind_var[T](self.keys._read(i)))


def _starts[V: _IndexedView & _ScalarFields, //, gpu: Bool](ctx: _Context, var keys: V) raises -> Dynamic[.int64, 1]:
    _check_size(len(keys))
    var flags = rebind_var[Dynamic[.int32, 1]](_dense[gpu](ctx, _Changes(keys^)))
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
        var starts = _starts[gpu](keys.context(), _tile(keys))
        var runs = _Runs(_tile(keys), _tile(starts))
        return rebind_var[_SegmentResult[X.dtype, .int64]](_dense[gpu](keys.context(), runs))

    return _execute(_on_host(keys), launch)


@fieldwise_init
struct _Groups[
    K: _IndexedView & _ScalarFields, I: _IndexedView & _ScalarFields,
    V: _IndexedView & _ScalarFields, C: Fold, make: def() thin -> C,
](_IndexedView, _ScalarFields):
    comptime Element = Tuple[Self.K.Element, Self.C.Out]
    var runs: _Runs[Self.K, Self.I]
    var values: Self.V

    def __len__(self) -> Int:
        return len(self.runs)

    def _read(self, i: Int) -> Self.Element:
        var first = self.runs.start(i)
        var value = _FoldRows[Self.C, Self.make]._range(self.values, first, self.runs.start(i + 1) - first)
        return (self.runs.keys._read(first), value^)


def _group[
    C: Fold, K: TensorLike, V: TensorLike, //, make: def() thin -> C,
](keys: K, values: V) raises -> _SegmentResult[K.dtype, _ScalarDType[C.Out]]:
    comptime assert K.dtype.is_integral(), "grouping requires integral keys"
    comptime assert C.Input == Scalar[V.dtype], "group input must match the values"
    _FoldRows[C, make]._check()
    _vector(keys)
    _vector[False](values)
    if values.size() != keys.size():
        raise Error("each value requires exactly one key")
    _check_size(keys.size())
    comptime Out = _SegmentResult[K.dtype, _ScalarDType[C.Out]]

    def launch[gpu: Bool]() raises {imm} -> Out:
        comptime if _MetalBelow[gpu, 3]:
            raise Error("tensor row fold on Metal requires -O3")
        else:
            # Stable sorting preserves the original order within each run.
            # Sort only first positions to restore first-seen key order.
            var order = argsort[gpu=gpu](keys)
            var sorted_keys = _Reindexed(_tile(keys), _tile(order))
            var starts = _starts[gpu](keys.context(), sorted_keys.copy())
            var heads = _Reindexed(_tile(order), _tile(starts))
            var first = rebind_var[Dynamic[.int64, 1]](_dense[gpu](keys.context(), heads))
            var seen = argsort[gpu=gpu](first)
            var runs = _Runs(sorted_keys^, _tile(starts))
            var input = _Reindexed(_tile(values), _tile(order))
            var groups = _Groups[type_of(runs.keys), type_of(runs.starts), type_of(input), C, make](runs^, input^)
            var result = _Reindexed(groups^, _tile(seen))
            return rebind_var[Out](_dense[gpu](keys.context(), result))

    return _execute(_on_host(keys, values), launch)
