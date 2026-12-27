# error: L.Encoding.Word == R.Encoding.Word
from _fp_gpu._reduction import _ProductCodec, _SumCodec
from test_ordered_reduction import AllCodec


def main():
    _ = _ProductCodec[AllCodec, _SumCodec].Size
