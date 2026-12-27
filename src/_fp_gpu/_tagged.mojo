"""Lossless active-payload encodings for optional values and results."""

from std.builtin.rebind import rebind_var
from std.collections import Array
from fp.algebra._parallel import _ParallelMonoid
from fp.data._result import Result, Ok, Err
from ._reduction import _ReductionCodec, _copy_words


@inline(.always)
def _tagged[tag: Int, size: Int, dtype: DType, n: Int](
    payload: Array[Scalar[dtype], n],
) -> Array[Scalar[dtype], size]:
    var words = Array[Scalar[dtype], size](fill=0)
    words[0] = Scalar[dtype](tag)
    _copy_words[0, 1, n](payload, words)
    return words^


@inline(.always)
def _active[C: _ReductionCodec, dtype: DType, n: Int](
    words: Array[Scalar[dtype], n],
) -> C.Execution.Algebra.Value:
    var payload = Array[Scalar[C.Word], C.Size](fill=0)
    _copy_words[1, 0, C.Size](words, payload)
    return C.decode(payload)


struct _OptionalCodec[P: _ParallelMonoid, A: _ReductionCodec](_ReductionCodec):
    """Zero denotes absence. No representation is reserved in the payload."""
    comptime Execution = Self.P
    comptime Word = Self.A.Word
    comptime Size = Self.A.Size + 1
    comptime Value = Optional[Self.A.Execution.Algebra.Value]

    @staticmethod
    def encode(var value: Self.Execution.Algebra.Value) -> Self.Words:
        comptime assert Self.Execution.Algebra.Value == Self.Value
        var item = rebind_var[Self.Value](value^)
        if item:
            return _tagged[1, Self.Size](Self.A.encode(item.unsafe_take()))
        return Self.Words(fill=0)

    @staticmethod
    def decode(words: Self.Words) -> Self.Execution.Algebra.Value:
        comptime assert Self.Execution.Algebra.Value == Self.Value
        var result: Self.Value = None
        if words[0] != 0:
            result = Optional(_active[Self.A](words))
        return rebind_var[Self.Execution.Algebra.Value](result^)


struct _ResultCodec[P: _ParallelMonoid, A: _ReductionCodec, E: _ReductionCodec](
    _ReductionCodec
) where A.Word == E.Word:
    """Use Result's tag order. Only the active branch contributes words."""
    comptime Execution = Self.P
    comptime Word = Self.A.Word
    comptime Size = 1 + max(Self.A.Size, Self.E.Size)
    comptime Value = Result[Self.A.Execution.Algebra.Value, Self.E.Execution.Algebra.Value]

    @staticmethod
    def encode(var value: Self.Execution.Algebra.Value) -> Self.Words:
        comptime assert Self.Execution.Algebra.Value == Self.Value
        var item = rebind_var[Self.Value](value^)
        if item.is_ok():
            return _tagged[0, Self.Size](Self.A.encode(item^._take_ok()))
        # Restate the shared word type established by the codec constraint.
        return rebind_var[Self.Words](_tagged[1, Self.Size](Self.E.encode(item^._take_err())))

    @staticmethod
    def decode(words: Self.Words) -> Self.Execution.Algebra.Value:
        comptime assert Self.Execution.Algebra.Value == Self.Value
        var result: Self.Value
        if words[0] == 0:
            result = Ok(_active[Self.A](words))
        else:
            result = Err(_active[Self.E](words))
        return rebind_var[Self.Execution.Algebra.Value](result^)
