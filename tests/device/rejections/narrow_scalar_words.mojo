# error: scalar transport requires identical types or lossless integer widening
from _fp_gpu._value_codec import _ScalarWords


def main():
    _ = _ScalarWords[.uint32, .uint16].encode(UInt32.max)
