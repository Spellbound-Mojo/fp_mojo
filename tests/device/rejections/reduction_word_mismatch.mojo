# error: L.Encoding.Word == R.Encoding.Word
from _fp_gpu._reduction import _SumCodec
from support.codecs import _ProductCodec
from test_ordered_reduction import AllCodec


def main():
    _ = _ProductCodec[AllCodec, _SumCodec].Size
