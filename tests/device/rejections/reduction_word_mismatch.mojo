# error: L.Word == R.Word
from _fp_gpu._reduction import _ProductCodec
from _fp_gpu.selection import _SumCodec
from test_ordered_reduction import AllCodec


def main():
    _ = _ProductCodec[AllCodec, _SumCodec].Size
