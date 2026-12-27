"""One allocation-free calculation shared by the host control and GPU kernel.

Inputs in [-32, 32] cover both branches, empty folds and repeated partial calls.
All owners are kernel-local; no library object is implicitly transferred.
"""
from fp.functions import flow, compose, flip, partial, as_unary, pipeline, tupled, split, merge
from fp.iteration import fold_left, iterated
from fp.control import fori_loop, while_loop
from fp.algebra import map, flat_map, IdentityFamily
from fp.data import Result, Ok, Err
from fp.adt import Data, Cases, Choice, Value
import fp

comptime Width = 32
comptime Output = SIMD[DType.int64, Width]
comptime Vector = SIMD[DType.int32, 4]


def twice(var x: Int) -> Int:
    return x * 2


def increment(var x: Int) -> Int:
    return x + 1


def decimal(left: Int, right: Int) -> Int:
    return 10 * left + right


def step(var total: Int, var value: Int) -> Int:
    return total * 3 + value


def positive(var x: Int) -> Optional[Int]:
    return Optional(x) if x > 0 else Optional[Int]()


def add(var a: Int, var b: Int) -> Int:
    return a + b


def negative(x: Int) -> Bool:
    return x < 0


def success(value: Int) -> Int:
    return value + 1


def failure(value: Int) -> Int:
    return -value - 1


@fieldwise_init
struct Number(Copyable):
    var value: Int


@fieldwise_init
struct Pair(Copyable):
    var left: Int
    var right: Int


struct Shape(Data):
    comptime Layer[R: Value] = Cases[Number, Pair]


def number(n: Number) -> Int:
    return n.value + 3


def pair(p: Pair) -> Int:
    return p.left - p.right


def vector_twice(var value: Vector) -> Vector:
    return value * 2


def vector_increment(var value: Vector) -> Vector:
    return value + 1


def core(x: Int) -> Output:
    """Compare each output separately. Every callback has error type Never."""
    var result = Output(0)
    result[0] = Int64(as_unary(twice).call(x))
    var forward = flow(increment, twice)
    var backward = compose(increment, twice)
    result[1] = Int64(forward(x))
    result[2] = Int64(backward(x))
    var reversed = flip(decimal)
    result[3] = Int64(reversed(x, 3))
    var captured = x
    var bound = partial(decimal, captured)
    captured += 100
    result[4] = Int64(bound(3) + bound(4))
    var count = abs(x) % 5
    result[5] = Int64(fold_left(range(1, count + 1), x, step))
    var value: Result[Int, Int] = Ok(x)
    if x < 0:
        value = Err(-x)
    result[6] = Int64(value.fold(success, failure))
    var subject: Choice[Shape] = Number(x)
    if x % 2 != 0:
        subject = Pair(x, 2)
    result[7] = Int64(fp.match(subject, number, pair))
    var vector = Vector(0)
    comptime for lane in range(4):
        vector[lane] = Int32(x + lane)
    var vector_flow = flow(vector_twice, vector_increment)
    var lanes = vector_flow(vector)
    comptime assert type_of(lanes) == Vector
    comptime for lane in range(4):
        result[8 + lane] = Int64(lanes[lane])
    result[12] = Int64(fold_left(range(0), x, step))
    result[13] = Int64(flow[Int]()(x))
    result[14] = Int64(captured)
    result[15] = Int64(value.is_ok())

    result[16] = Int64(pipeline(x).then(twice).then(increment).get())
    result[17] = Int64(tupled(decimal)((3, x)))
    var branches = split(twice, increment)((x, count))
    result[18] = Int64(branches[0] - branches[1])
    var both = merge(increment, twice)(x)
    result[19] = Int64(both[0] * both[1])
    result[20] = Int64(map[IdentityFamily](x, increment))
    result[21] = Int64(map(Optional(x), twice).value())
    result[22] = Int64(Bool(flat_map(Optional(x), positive)))
    result[23] = Int64(map(value^, twice).fold(success, failure))

    result[24] = Int64(fori_loop(0, count, add, x))
    result[25] = Int64(while_loop(negative, increment, x))
    result[26] = Int64(iterated(range(count)).map(twice).sum())
    result[27] = Int64(iterated(range(count)).filter(lambda i: i % 2 == 0).fold_left(step, x))
    result[28] = Int64(iterated(range(count)).zip_with(range(1, 4), add).sum())
    result[29] = Int64(iterated(range(count)).scan_left(add, x).sum())
    result[30] = Int64(iterated(range(x, x + 4)).filter_map(positive).sum())
    result[31] = Int64(iterated(range(count)).map(lambda (i) -> Int: i + x).sum())
    return result


def expected(x: Int) -> Output:
    """Independent arithmetic oracle, used only by the host-side checks."""
    var result = Output(0)
    result[0] = Int64(2*x)
    result[1] = Int64(2*x+2)
    result[2] = Int64(2*x+1)
    result[3] = Int64(30+x)
    result[4] = Int64(20*x+7)
    var total = x
    for digit in range(1, abs(x)%5+1):
        total = 3*total+digit
    result[5] = Int64(total)
    result[6] = Int64(x+1 if x >= 0 else x-1)
    result[7] = Int64(x+3 if x%2 == 0 else x-2)
    comptime for lane in range(4):
        result[8+lane] = Int64(2*(x+lane)+1)
    result[12] = Int64(x)
    result[13] = Int64(x)
    result[14] = Int64(x+100)
    result[15] = Int64(x>=0)
    var n = abs(x) % 5
    result[16] = Int64(2*x + 1)
    result[17] = Int64(30 + x)
    result[18] = Int64(2*x - n - 1)
    result[19] = Int64((x + 1) * 2*x)
    result[20] = Int64(x + 1)
    result[21] = Int64(2*x)
    result[22] = Int64(x > 0)
    result[23] = Int64(2*x + 1 if x >= 0 else x - 1)
    result[24] = Int64(x + n*(n-1)//2)
    result[25] = Int64(max(0, x))
    result[26] = Int64(n*(n-1))
    var filtered = x
    var prefix = x
    var accumulated = x
    for i in range(n):
        if i % 2 == 0:
            filtered = 3*filtered + i
        prefix += i
        accumulated += prefix
    result[27] = Int64(filtered)
    result[28] = Int64(min(n, 3) * min(n, 3))
    result[29] = Int64(accumulated)
    var kept = 0
    for i in range(x, x+4):
        if i > 0:
            kept += i
    result[30] = Int64(kept)
    result[31] = Int64(n*x + n*(n-1)//2)
    return result
