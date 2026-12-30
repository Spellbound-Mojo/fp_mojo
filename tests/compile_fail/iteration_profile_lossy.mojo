# error: integer profile requires lossless native Int bounds
from support.profile import _IntegerProfile


def main():
    var data: List[UInt64] = [0, 18446744073709551615]
    _ = _IntegerProfile[.uint64](data^)
