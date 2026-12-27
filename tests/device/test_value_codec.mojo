"""Transport a native error payload independently and reuse one Boolean layout."""

from std.testing import assert_equal, assert_true
from fp.data import Err, Ok, Result
from fp.algebra import BoolAllMonoid, BoolAnyMonoid
from fp.algebra._parallel import _ParallelMonoid
from _fp_gpu._value_codec import _ValueCodec, _ScalarWords, _BooleanWords, _ProductWords
from _fp_gpu._tagged import _OptionalWords, _ResultWords
from _fp_gpu._reduction import _Encoded, _combine_words


@fieldwise_init
struct Status(Movable):
    var code: UInt32


struct StatusWords(_ValueCodec):
    comptime Value = Status
    comptime Word = DType.uint32
    comptime Size = 1

    @staticmethod
    def encode(var value: Self.Value) -> Self.Words:
        return [value.code]

    @staticmethod
    def decode(words: Self.Words) -> Self.Value:
        return Status(words[0])


struct All(_ParallelMonoid):
    comptime Algebra = BoolAllMonoid


struct Any(_ParallelMonoid):
    comptime Algebra = BoolAnyMonoid


def main() raises:
    comptime Payload = _ResultWords[_ScalarWords[.uint32], StatusWords]
    for code in [UInt32(0), UInt32(17), UInt32.max]:
        var result: Result[UInt32, Status] = Err(Status(code))
        var restored = Payload.decode(Payload.encode(result^))
        assert_equal(restored._err().value.code, code)
    var success: Result[UInt32, Status] = Ok(UInt32.max)
    assert_equal(Payload.decode(Payload.encode(success^))._ok().value, UInt32.max)

    comptime Fields = _ProductWords[_BooleanWords[.uint32], _ScalarWords[.uint32]]
    comptime Maybe = _OptionalWords[Fields]
    var absent: Maybe.Value = None
    assert_true(not Maybe.decode(Maybe.encode(absent^)))
    var present = Optional((False, UInt32.max))
    assert_equal(Maybe.decode(Maybe.encode(present^)).value(), (False, UInt32.max))

    comptime AllValues = _Encoded[All, _BooleanWords[.uint32]]
    comptime AnyValues = _Encoded[Any, _BooleanWords[.uint32]]
    var left = _BooleanWords[.uint32].encode(True)
    var right = _BooleanWords[.uint32].encode(False)
    assert_equal(AllValues.decode(_combine_words[AllValues](left, right)), False)
    assert_equal(AnyValues.decode(_combine_words[AnyValues](left, right)), True)
