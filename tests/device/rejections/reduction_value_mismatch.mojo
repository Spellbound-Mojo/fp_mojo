# error: encoding and algebra must have the same value type
from fp.algebra import BoolAllMonoid
from fp.arrays import ParallelMonoid
from _fp_gpu._value_codec import _ScalarWords
from _fp_gpu._reduction import _Encoded


struct All(ParallelMonoid):
    comptime Algebra = BoolAllMonoid


def main():
    _ = _Encoded[All, _ScalarWords[.uint32]].encode(True)
