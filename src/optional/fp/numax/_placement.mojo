"""Establish a single execution context before borrowing or launching."""

from layout import TileTensor, TensorLayout, row_major
from std.sys import has_accelerator
from std.sys.compile import optimization_level
from std.sys.defines import is_defined
from std.sys.info import CompilationTarget, size_of
from numax.core import TensorLike
from numax.core.rowwise import RowCoord, reduce_all
from numax.core.tensor import Static, Dynamic, empty_dyn
from std.builtin.rebind import downcast, rebind_var
from max.algorithm import elementwise
from max.gpu.host import DeviceContext
from std.utils.coord import Coord


# TensorLike exposes its context with the target erased. Only launch
# code restores a static target after residency validation.
comptime _Context = DeviceContext.Unknown


comptime _MetalBelow[gpu: Bool, level: Int] = (
    gpu and CompilationTarget.is_macos() and Int(optimization_level) < level
)


def _execute[R: Movable & Deinitable, F: def[gpu: Bool]() raises -> R, //](
    host: Bool, var launch: F,
) raises -> R:
    if host:
        return launch[False]()
    comptime if has_accelerator() and not is_defined["NUMAX_CPU_ONLY"]():
        return launch[True]()
    else:
        raise Error("device tensor requires an accelerator-enabled build")


def _on_host[*Others: TensorLike](*others: *Others) raises -> Bool:
    comptime assert Others.length > 0, "expected a tensor input"
    ref x = others[0]
    # Resolve residency before borrowing a mutable destination for launch.
    # CPU memory is directly addressable even across distinct CPU contexts.
    var host = x.on_host()
    var ctx = x.context()
    if (ctx.api() == "cpu") != host:
        raise Error("inconsistent tensor context")
    comptime if Others.length > 1:
        comptime for i in range(1, Others.length):
            if others[i].on_host() != host or (not host and others[i].context() != ctx):
                raise Error("numerical tensors must share a device context")
    return host


def _vector[X: TensorLike, //, contiguous: Bool = True](x: X) raises:
    comptime assert X.rank == 1, "expected a vector"
    if x.size() > 1:
        comptime if contiguous:
            if x.stride_at(0) != 1:
                raise Error("expected a contiguous vector")
        else:
            if x.stride_at(0) <= 0:
                raise Error("expected a positive vector stride")


def _equal_vectors[X: TensorLike, Y: TensorLike](left: X, right: Y) raises:
    if left.size() != right.size():
        raise Error("numerical zip requires equal lengths")


def _shape[X: TensorLike, Y: TensorLike](x: X, y: Y) raises:
    comptime assert X.rank == Y.rank, "expected equal tensor ranks"
    comptime for i in range(X.rank):
        if x.dim[i]() != y.dim[i]():
            raise Error("expected equal tensor shapes")


# Validate the physical span before a native gather. A caller-supplied
# destination and any direct linear read still require a dense layout.
def _contiguous[X: TensorLike](x: X) raises -> Bool:
    if not x.size():
        return True
    var dense = True
    var stride = 1
    var last = 0
    for axis in range(X.rank - 1, -1, -1):
        var n = x.dim_at(axis)
        if n > 1:
            var step = x.stride_at(axis)
            if step <= 0 or step > (Int.max - last) // (n - 1):
                raise Error("expected positive representable tensor strides")
            last += (n - 1) * step
            dense &= step == stride
        stride *= n
    return dense


def _layout[X: TensorLike, //, output: Bool](x: X) raises:
    comptime if X.rank == 1:
        _vector[output](x)
    else:
        comptime assert X.rank > 1, "expected a vector or higher-rank tensor"
        if not _contiguous(x):
            raise Error("expected a contiguous row-major tensor")


comptime _Linear[L: TensorLayout] = L if L.rank == 1 else type_of(row_major(Coord(0)))


def _linear[X: TensorLike](ref x: X) -> TileTensor[X.dtype, _Linear[X.LayoutType], origin_of(x)]:
    # Only a checked contiguous layout can discard its axes. Keep the
    # original borrow, including its mutability, and every vector stride.
    comptime if X.rank == 1:
        return rebind_var[TileTensor[X.dtype, _Linear[X.LayoutType], origin_of(x)]](x.tile())
    else:
        var flat = TileTensor(x.tile().unsafe_ptr(), row_major(Coord(x.size())))
        return rebind_var[TileTensor[X.dtype, _Linear[X.LayoutType], origin_of(x)]](flat)


def _domain[broadcast: Bool, O: TensorLike, *Xs: TensorLike, gather: Bool = False](target: O, *inputs: *Xs) raises:
    # Validate extents even if one axis is empty. A repeated operand
    # has its own length check when the axis is bound.
    comptime for i in range(Xs.length):
        comptime if not (broadcast and i == 1) and (O.rank != 1 or Xs[i].rank != 1):
            _shape(target, inputs[i])
        comptime if not gather or Xs[i].rank == 1:
            _layout[False](inputs[i])


def _destination[broadcast: Bool, O: TensorLike, *Xs: TensorLike](target: O, *inputs: *Xs) raises:
    _ = _on_host(target, *inputs)
    _layout[True](target)
    _domain[broadcast](target, *inputs)
    _disjoint(target, *inputs)


def _disjoint[O: TensorLike, *Xs: TensorLike](target: O, *inputs: *Xs) raises:
    # Separate TensorView values may refer to the same storage. Compare
    # byte distances, since a map may change the element width.
    comptime for i in range(Xs.length):
        ref x = inputs[i]
        if target.size() and x.size():
            var start = UInt(target.tile().unsafe_ptr())
            var src = UInt(x.tile().unsafe_ptr())
            # Include gaps when reserving the physical span. Compare
            # element offsets without forming an end pointer.
            var overlap = (
                (src - start) // UInt(size_of[Scalar[O.dtype]]()) < UInt(target.size())
                if start <= src else
                (start - src) // UInt(size_of[Scalar[Xs[i].dtype]]())
                <= UInt(x.size() - 1) * UInt(max(1, x.stride_at(0)) if Xs[i].rank == 1 else 1)
            )
            if overlap:
                raise Error("destination must be disjoint from every input")


def _each[
    F: ImplicitlyCopyable & RegisterPassable & def[w: Int, alignment: Int = 1](Coord),
    //, gpu: Bool,
](ctx: DeviceContext.Unknown, n: Int, f: F) raises:
    # One independent task owns a whole ordered segment. The NuMax maps
    # accept numerical lanes and cannot pass a segment index to the step.
    if n:
        # TensorLike erases the context target. Restore it only after checking
        # the context, since MAX requires a static target for elementwise.
        comptime if gpu:
            elementwise[1](f, Coord(n), rebind_var[DeviceContext[]](ctx))
        else:
            elementwise[1](f, Coord(n), rebind_var[DeviceContext.CPU](ctx))


comptime _TileContribution[d: DType] = (
    def[w: Int](SIMD[d, w], RowCoord[1]) -> SIMD[d, w]
) & ImplicitlyCopyable & RegisterPassable


def _scalar_destination[O: TensorLike](target: O) raises:
    if target.size() != 1:
        raise Error("scalar reduction requires exactly one output slot")


def _floating[op: StaticString, O: AnyType, X: TensorLike, F: _TileContribution[X.dtype], *Others: TensorLike](
    mut result: O, x: X, contribute: F, *others: *Others,
) raises:
    # Keep the host scalar and resident routes on the same contribution.
    # Only a scalar return needs the temporary and the read of slot zero.
    comptime read = O == Scalar[X.dtype]
    var host = _on_host(x, *others)
    _vector(x)
    comptime if not read:
        comptime T = downcast[O, TensorLike]
        comptime assert T.dtype == X.dtype, "destination must match the reduction"
        _destination[False](rebind[T](result), x, *others)
        _scalar_destination(rebind[T](result))

    def launch[gpu: Bool]() raises {imm x, imm contribute, mut result}:
        comptime if _MetalBelow[gpu, 2]:
            if x.size():
                comptime if op == "sum":
                    raise Error("NuMax sum on Metal requires -O2 or -O3")
                else:
                    raise Error("NuMax product on Metal requires -O2 or -O3")
        comptime if read:
            ref scalar = rebind[Scalar[X.dtype]](result)
            scalar = _total[gpu, op](x, contribute)
        else:
            comptime T = downcast[O, TensorLike]
            comptime assert T.dtype == X.dtype
            _total_into[gpu, op](rebind[T](result), x, contribute)
            x.context().synchronize()

    _execute(host, launch)


def _identity[op: StaticString, d: DType]() -> Scalar[d]:
    comptime assert op == "sum" or op == "prod"
    return Scalar[d](1 if op == "prod" else 0)


def _total[
    X: TensorLike, F: _TileContribution[X.dtype],
    //, gpu: Bool, op: StaticString,
](x: X, contribute: F) raises -> Scalar[X.dtype]:
    # Callers check the operation-specific Metal optimization floor.
    # Both numerical maps and already-normalized flags reduce
    # on their context, with one explicit read of the completed total.
    if not x.size():
        return _identity[op, X.dtype]()
    var ctx = x.context()
    var out = Static[X.dtype, 1](ctx)
    _total_into[gpu, op](out, x, contribute)
    return out[0]


def _total_into[
    O: TensorLike, X: TensorLike, F: _TileContribution[X.dtype], //, gpu: Bool, op: StaticString,
](mut out: O, x: X, contribute: F) raises where O.dtype == X.dtype:
    comptime assert X.dtype == O.dtype
    var ctx = x.context()
    if not x.size():
        _put_one[gpu](out, _identity[op, O.dtype]())
        return
    reduce_all[monoid=op, gpu=gpu](
        x.tile(), out.tile_as[X.dtype](),
        contribute, x.size(), Optional(ctx)
    )


def _put_one[O: TensorLike, //, gpu: Bool](mut out: O, value: Scalar[O.dtype]) raises:
    var dst = out.tile()

    def put[w: Int, alignment: Int = 1](pos: Coord) {var value, var dst}:
        dst[0] = value

    _each[gpu](out.context(), 1, put)


def _constant[d: DType, //, gpu: Bool](ctx: _Context, value: Scalar[d]) raises -> Dynamic[d, 1]:
    var result = empty_dyn[d, 1](1, ctx=ctx)
    _put_one[gpu](result, value)
    ctx.synchronize()
    return result^
