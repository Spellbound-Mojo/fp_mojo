"""Run parallel and sequential algebras through public imports only."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import Expression, Prefix, Reduction, Scan
from fp.algebra import SIMDSumMonoid
from fp_gpu import (
    Batch, ParallelMonoid, ProductWords, ScalarWords, resident,
    enqueue_reduce, enqueue_prefix, enqueue, reduction_scratch, prefix_scratch,
)


struct Bounded(ParallelMonoid):
    # Either at most 99 inputs in [1, 7] or alternating +/- Int32.max.
    # The latter bounds every contiguous sum, but not arbitrary subsets.
    comptime Algebra = SIMDSumMonoid[.int32, 1]


comptime Word = ScalarWords[.int32]
comptime Carry = ProductWords[Word, Word]


def advance(var carry: Tuple[Int32, Int32], var item: Int32) -> Tuple[Tuple[Int32, Int32], Int32]:
    var a = (carry[0] * 3 + item) % 101
    return ((a, carry[1] + item), a)


def check[reverse: Bool, exclusive: Bool](ctx: DeviceContext, n: Int) raises:
    var shape = Batch(3, n)
    var count = 3*n
    var data = ctx.enqueue_create_buffer[.int32](100)
    var host = ctx.enqueue_create_host_buffer[.int32](100)
    var h = TileTensor(host, row_major(100))
    for i in range(100):
        h[i] = Int32(i%7 + 1)
    ctx.enqueue_copy(data, host)
    var input = TileTensor(data, row_major(100)).as_imm()
    var source = Expression(resident(input).slice(0, count))
    var starts = Expression(resident(input).slice(0, 3).pair(resident(input).slice(3, 6)))
    var scratch = ctx.enqueue_create_buffer[.int32](prefix_scratch[Word](shape))
    var answer = ctx.enqueue_create_buffer[.int32](3)
    var prefix = ctx.enqueue_create_buffer[.int32](count+1)
    var final = ctx.enqueue_create_buffer[.int32](6)
    var output = ctx.enqueue_create_buffer[.int32](count+1)
    prefix.enqueue_fill(-1)
    output.enqueue_fill(-2)
    enqueue[Word](ctx, source, Prefix[Bounded, reverse, exclusive](3), scratch, answer, prefix)
    var scan = Scan[Tuple[Int32, Int32], Int32, Int32, advance, reverse](3)
    enqueue[Carry, Word](
        ctx, source, scan, starts, TileTensor(final, row_major(6)), TileTensor(output, row_major(count+1)),
    )
    ctx.synchronize()
    var total = Int32(0)
    with prefix.map_to_host() as p:
        with output.map_to_host() as y:
            with answer.map_to_host() as z:
                with final.map_to_host() as end:
                    var ranks = TileTensor(p, row_major(count+1))
                    var emitted = TileTensor(y, row_major(count+1))
                    var states = TileTensor(end, row_major(6))
                    for b in range(3):
                        var a = Int32(b+1)
                        var acc = Int32(0)
                        for i in range(n):
                            var j = b*n + (n-1-i if reverse else i)
                            var x = Int32(j%7 + 1)
                            a = (a*3 + x) % 101
                            assert_equal(emitted[j], a)
                            assert_equal(ranks[j], acc if exclusive else acc+x)
                            acc += x
                        assert_equal(states[2*b], a)
                        assert_equal(states[2*b+1], acc + Int32(b+4))
                        assert_equal(TileTensor(z, row_major(3))[b], acc)
                        total += acc
                    assert_equal(ranks[count], Int32(-1))
                    assert_equal(emitted[count], Int32(-2))
    if count:
        var needed = reduction_scratch[Word](count)
        var temp = ctx.enqueue_create_buffer[.int32](needed)
        enqueue[Word](ctx, source, Reduction[Bounded](), temp, answer)
        ctx.synchronize()
        with answer.map_to_host() as sums:
            assert_equal(TileTensor(sums, row_major(3))[0], total)
    var failed = False
    try:
        enqueue_prefix[Bounded, Word](ctx, resident(input).slice(0, count), Batch(3, n+1), scratch, answer, prefix)
    except:
        failed = True
    assert_true(failed)


def alternating(ctx: DeviceContext) raises:
    # Distant lanes of equal sign would overflow in a butterfly reduction.
    comptime n = 65
    var host = ctx.enqueue_create_host_buffer[.int32](n)
    var h = TileTensor(host, row_major(n))
    for i in range(n):
        h[i] = Int32.max if i % 2 == 0 else -Int32.max
    var data = ctx.enqueue_create_buffer[.int32](n)
    ctx.enqueue_copy(data, host)
    var source = resident(TileTensor(data, row_major(n)).as_imm())
    var scratch = ctx.enqueue_create_buffer[.int32](reduction_scratch[Word](n))
    var answer = ctx.enqueue_create_buffer[.int32](1)
    enqueue_reduce[Bounded, Word](ctx, source, scratch, answer)
    ctx.synchronize()
    with answer.map_to_host() as mapped:
        assert_equal(TileTensor(mapped, row_major(1))[0], Int32.max)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("public algebra requires an accelerator")
    alternating(ctx)
    for n in [0, 1, 33]:
        check[False, False](ctx, n)
        check[True, True](ctx, n)
