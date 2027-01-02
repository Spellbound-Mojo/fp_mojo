# error: fold input must match the packed values
from fp.arrays import Above
from fp.iteration import sum
from fp.numax import indexed
from numax.core.tensor import Static


def total() -> type_of(sum[.int64, 1]()):
    return sum[.int64, 1]()


def main() raises:
    var x = Static[.int32, 2, 2]()
    var packed = indexed().filter(Above(Int32(0))).compact(axis=1).run(x)
    _ = packed.fold[total]()
