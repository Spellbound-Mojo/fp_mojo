# error: raises Int
from fp.control import fori_loop
from test_loop_mapping import lower_bound
from test_bound_sources import Generated
from _fp_gpu._binding import _MappedBinding


def raising(var i: Int, var value: Int32) raises Int -> Int32:
    raise i


def apply(lower: Int, var bound: Int32) raises Int -> Int32:
    return fori_loop(lower, Int(bound), raising, Int32(0))


def main():
    var src = Generated.Args(0, 4)
    var arg = Int32(1)
    comptime Invalid = _MappedBinding[
        Generated, Int32, Int, Int32, lower_bound[.int32], apply, origin_of(src), origin_of(arg),
    ]
    _ = Invalid.View
