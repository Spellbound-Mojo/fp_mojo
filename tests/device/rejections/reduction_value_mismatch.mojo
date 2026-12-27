# error: encoding and algebra must have the same value type
from fp.algebra import BoolAllMonoid
from fp.algebra._parallel import _ParallelMonoid
from _fp_gpu._value_codec import _ScalarWords
from _fp_gpu._reduction import _Encoded


struct All(_ParallelMonoid):
    comptime Algebra = BoolAllMonoid


def main():
    _ = _Encoded[All, _ScalarWords[.uint32]].encode(True)
