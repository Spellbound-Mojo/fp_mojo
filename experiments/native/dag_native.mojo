"""Cost probe for reusable, validated, child-before-parent expression tables.

The two integer columns describe a leaf (-1, payload) or a binary node
(left, right). Every node must be reachable from the two final roots.
This experimental encoding has no public API or general graph semantics.
"""

from layout import TileTensor, row_major
from std.math import max, ceildiv
from std.sys.info import size_of
from std.memory import ImmPointer
from max.gpu.host import DeviceContext, DeviceBuffer
from std.time import perf_counter_ns
from std.testing import assert_equal, assert_true
from fp.adt.graph import GraphScratch, dag_fold_memoized
from fp.iteration._sources import _IndexedView
from _fp_gpu._binding import _TensorBinding, _DeviceBinding
from _fp_gpu._batch import _ProductBinding
from indexed_dag import Graph, Fold, validate, evaluate, kernel


def input[dtype: DType](i: Int) -> Scalar[dtype]:
    return Scalar[dtype](i % 251)


def operation[dtype: DType](leaf: Bool, payload: Int32, x: Scalar[dtype], a: Scalar[dtype], b: Scalar[dtype]) -> Scalar[dtype]:
    if leaf:
        return (x % 251 + Scalar[dtype](payload % 251)) % 251
    return (a * 3 + b * 7) % 251


def longest_path[dtype: DType](leaf: Bool, payload: Int32, x: Scalar[dtype], a: Scalar[dtype], b: Scalar[dtype]) -> Scalar[dtype]:
    if leaf:
        return (x % 251 + Scalar[dtype](payload % 251)) % 251
    return max(a, b) + 1


def node(mode: Int, i: Int, n: Int) -> Tuple[Int32, Int32]:
    if i == 0 or (mode == 1 and i < (n+1)//2):
        return (-1, Int32(i))
    if mode == 0:
        return (Int32(i-1), Int32(i-1))
    if mode == 1:
        var left = 2*(i-(n+1)//2)
        return (Int32(left), Int32(left+1))
    return (Int32(max(0, i-2)), Int32(i-1))


def check[N: Int, dtype: DType](ctx: DeviceContext, mode: Int, count: Int) raises:
    comptime T = Scalar[dtype]
    var started = perf_counter_ns()
    var left = ctx.enqueue_create_host_buffer[DType.int32](N)
    var right = ctx.enqueue_create_host_buffer[DType.int32](N)
    var l = List[Int32](length=N, fill=0)
    var r = List[Int32](length=N, fill=0)
    var upload_l = TileTensor(left, row_major(N))
    var upload_r = TileTensor(right, row_major(N))
    for i in range(N):
        var pair = node(mode, i, N)
        l[i] = pair[0]
        r[i] = pair[1]
        upload_l[i] = l[i]
        upload_r[i] = r[i]
    from fp.iteration._views import _pair_fields
    # Native host storage is a borrowed indexed source.
    from fp.iteration._sources import _SpanView
    from fp.iteration._views import _ZipView
    var ls = Span(l)
    var rs = Span(r)
    comptime V = _SpanView[Int32, type_of(ls).origin]
    comptime W = _SpanView[Int32, type_of(rs).origin]
    var view = _ZipView[V, W, Tuple[Int32, Int32], _pair_fields[Int32, Int32]](V(ls), W(rs))
    validate[N](view)
    var prepared = perf_counter_ns()
    var dl = ctx.enqueue_create_buffer[DType.int32](N)
    var dr = ctx.enqueue_create_buffer[DType.int32](N)
    var result = ctx.enqueue_create_buffer[dtype](2*count)
    ctx.enqueue_copy(dl, left)
    ctx.enqueue_copy(dr, right)
    var a = TileTensor(dl, row_major(N)).as_imm()
    var b = TileTensor(dr, row_major(N)).as_imm()
    comptime L = _TensorBinding[DType.int32, type_of(row_major(Int(1))), type_of(a).origin]
    comptime R = _TensorBinding[DType.int32, type_of(row_major(Int(1))), type_of(b).origin]
    comptime B = _ProductBinding[L, R]
    var args = B.Args(a.copy(), b.copy())
    B.validate(args, N)
    ctx.synchronize()
    var transferred = perf_counter_ns()
    print("dag", N, dtype, mode, count, "prepare/upload ns", prepared-started, transferred-prepared, "memo bytes/input", N*size_of[T]())
    verify[N, dtype, B, type_of(view), operation[dtype]](ctx, view, args, result, count)
    verify[N, dtype, B, type_of(view), longest_path[dtype]](ctx, view, args, result, count)


def verify[N: Int, dtype: DType, B: _DeviceBinding, V: _IndexedView,
           operation: def(Bool, Int32, Scalar[dtype], Scalar[dtype], Scalar[dtype]) thin -> Scalar[dtype]](
    ctx: DeviceContext, view: V, args: B.Args,
    mut result: DeviceBuffer[dtype], count: Int,
) raises:
    comptime T = Scalar[dtype]
    var graph = Graph(ImmPointer(to=view))
    var scratch = GraphScratch[T]()
    var expected = List[Tuple[T, T]](capacity=count)
    var checksum = T(0)
    var started = perf_counter_ns()
    for i in range(count):
        var fold = Fold[dtype, V, origin_of(view), operation](ImmPointer(to=view), T(i % 251), 0)
        var a = dag_fold_memoized(graph, N-1, fold, scratch)
        var b = dag_fold_memoized(graph, N-2, fold, scratch, keep_memo=True)
        assert_equal(fold.calls, N)
        expected.append((a, b))
        checksum = (checksum + (a+b)%251) % 251
    var folded = perf_counter_ns()
    var flat_sum = T(0)
    for i in range(count):
        var actual = evaluate[N, dtype, V, operation](view, T(i%251))
        assert_equal(actual[0], expected[i][0])
        assert_equal(actual[1], expected[i][1])
        flat_sum = (flat_sum + (actual[0]+actual[1])%251) % 251
    var flat_done = perf_counter_ns()
    assert_equal(checksum, flat_sum)
    print("fold/flat ns", folded-started, flat_done-folded)
    var output = TileTensor(result, row_major(2*count))
    for trial in range(6):
        var begin = perf_counter_ns()
        ctx.enqueue_function[kernel[N, dtype, B, operation, input[dtype]]](args, output, Int32(count), grid_dim=ceildiv(count,128), block_dim=128)
        ctx.synchronize()
        print("completed kernel ns", trial, perf_counter_ns()-begin)
    with result.map_to_host() as mapped:
        var actual = TileTensor(mapped, row_major(2*count))
        for i in range(count):
            var flat = evaluate[N,dtype,V,operation](view,T(i%251))
            assert_equal(actual[2*i], flat[0])
            assert_equal(actual[2*i+1], flat[1])
            assert_equal(actual[2*i], expected[i][0])
            assert_equal(actual[2*i+1], expected[i][1])


def main() raises:
    var ctx = DeviceContext()
    for mode in range(3):
        check[31, .int32](ctx, mode, 4096)
    check[31, .int32](ctx, 2, 1)
    check[127, .int32](ctx, 2, 4096)
    check[31, .int16](ctx, 2, 4096)
    check[31, .int16](ctx, 2, 1)
    reject_invalid()


def reject_invalid() raises:
    from fp.iteration._sources import _SpanView
    from fp.iteration._views import _ZipView, _pair_fields
    for mode in range(6):
        var left: List[Int32] = [-1, 0, 1]
        var right: List[Int32] = [0, 0, 0]
        right[0] = Int32.max
        if mode == 0:
            left[1] = -2
        elif mode == 1:
            left[1] = 3
        elif mode == 2:
            right[1] = -1
        elif mode == 3:
            left[1] = 2
        else:
            left[1] = -1
            left[2] = -1
        if mode == 5:
            left = [-1, 0]
            right = [0, 0]
        var l = _SpanView(Span(left))
        var r = _SpanView(Span(right))
        var view = _ZipView[type_of(l), type_of(r), Tuple[Int32,Int32], _pair_fields[Int32,Int32]](l^, r^)
        var rejected = False
        try:
            validate[3](view)
        except:
            rejected = True
        assert_true(rejected)
