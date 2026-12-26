# error: @7 violated constraint
from fp.iteration._profile import _IntegerProfile


def main():
    var data: List[UInt64] = [0, 18446744073709551615]
    _ = _IntegerProfile[.uint64](data^)
