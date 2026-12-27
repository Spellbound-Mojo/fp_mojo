"""Lossless native-word representations independent of execution algebra."""

from std.collections import Array
from std.sys.info import size_of


trait _ValueCodec:
    """Encode native values with pure, repeatable, non-raising operations.

    Words preserve the active native value and support the intended transport.
    Values cannot contain lane-local references or transfer resource ownership
    between lanes. Each transport checks its own word and layout requirements.
    """
    comptime Value: Movable & Deinitable
    comptime Word: DType
    comptime Size: Int
    comptime Words = Array[Scalar[Self.Word], Self.Size]

    @staticmethod
    def encode(var value: Self.Value) -> Self.Words:
        ...

    @staticmethod
    def decode(words: Self.Words) -> Self.Value:
        ...


struct _ScalarWords[dtype: DType, word: DType = dtype](_ValueCodec):
    """Keep native scalars or widen integer fields into a common row word."""
    comptime Value = Scalar[Self.dtype]
    comptime Word = Self.word
    comptime Size = 1

    @staticmethod
    def _check():
        comptime if Self.dtype != Self.Word:
            comptime assert Self.dtype.is_integral() and Self.Word.is_integral() and (
                Self.dtype.is_signed() == Self.Word.is_signed()
            ) and size_of[Self.Value]() < size_of[Scalar[Self.Word]](), (
                "scalar transport requires identical types or lossless integer widening"
            )

    @staticmethod
    def encode(var value: Self.Value) -> Self.Words:
        Self._check()
        return [value.cast[Self.Word]()]

    @staticmethod
    def decode(words: Self.Words) -> Self.Value:
        Self._check()
        return words[0].cast[Self.dtype]()


struct _BooleanWords[dtype: DType](_ValueCodec):
    comptime Value = Bool
    comptime Word = Self.dtype
    comptime Size = 1

    @staticmethod
    def encode(var value: Self.Value) -> Self.Words:
        return [Scalar[Self.Word](value)]

    @staticmethod
    def decode(words: Self.Words) -> Self.Value:
        return Bool(words[0])


@inline(.always)
def _copy_words[start: Int, target: Int, size: Int, src: DType, dst: DType, n: Int, m: Int](
    words: Array[Scalar[src], n], mut result: Array[Scalar[dst], m],
):
    # Mojo 1.3 needs native Array parameters to index associated word types.
    comptime assert src == dst
    comptime assert size > 0 and 0 <= start <= n - size and 0 <= target <= m - size
    comptime for i in range(size):
        result[target + i] = rebind[Scalar[dst]](words[start + i])


struct _ProductWords[
    L: _ValueCodec, R: _ValueCodec,
](_ValueCodec) where (
    L.Word == R.Word
):
    """Concatenate two lossless representations without interpreting their fields.

    A device row and each shuffle have a single native word type. Leaf codecs
    choose that representation independently of their native value type.
    """
    comptime Value = Tuple[Self.L.Value, Self.R.Value]
    comptime Word = Self.L.Word
    comptime Size = Self.L.Size + Self.R.Size

    @staticmethod
    def encode(var value: Self.Value) -> Self.Words:
        var (first, second) = value^
        var left = Self.L.encode(first^)
        var right = Self.R.encode(second^)
        var words = Self.Words(fill=0)
        _copy_words[0, 0, Self.L.Size](left, words)
        _copy_words[0, Self.L.Size, Self.R.Size](right, words)
        return words^

    @staticmethod
    def decode(words: Self.Words) -> Self.Value:
        var left = Array[Scalar[Self.L.Word], Self.L.Size](fill=0)
        var right = Array[Scalar[Self.R.Word], Self.R.Size](fill=0)
        _copy_words[0, 0, Self.L.Size](words, left)
        _copy_words[Self.L.Size, 0, Self.R.Size](words, right)
        return (Self.L.decode(left), Self.R.decode(right))


