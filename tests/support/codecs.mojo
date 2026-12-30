"""Reduction codecs used by the device and iterator qualification clients."""
from fp.algebra._parallel import ParallelMonoid
from support.parallel import _ParallelProduct, _ParallelSegments
from _fp_gpu._reduction import _ReductionCodec, _Encoded
from _fp_gpu._value_codec import _BooleanWords, _ProductWords


comptime _BooleanCodec[P: ParallelMonoid, dtype: DType] = _Encoded[P, _BooleanWords[dtype]]
struct _ProductCodec[
    L: _ReductionCodec, R: _ReductionCodec,
    P: ParallelMonoid = _ParallelProduct[L.Execution, R.Execution],
](_ReductionCodec) where L.Encoding.Word == R.Encoding.Word:
    comptime Execution = Self.P
    comptime Encoding = _ProductWords[Self.L.Encoding, Self.R.Encoding]


comptime _SegmentCodec[C: _ReductionCodec] = _Encoded[
    _ParallelSegments[C.Execution], _ProductWords[_BooleanWords[C.Encoding.Word], C.Encoding]
]
