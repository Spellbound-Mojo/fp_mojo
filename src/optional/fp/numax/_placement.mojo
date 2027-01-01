"""Establish a single execution context before borrowing or launching."""

from std.sys import has_accelerator
from std.sys.compile import optimization_level
from std.sys.defines import is_defined
from std.sys.info import CompilationTarget, size_of
from numax.core import TensorLike
from numax.core.rowwise import RowCoord, reduce_all
from numax.core.tensor import Static
from std.builtin.rebind import rebind_var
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


def _destination[O: TensorLike, *Xs: TensorLike](target: O, *inputs: *Xs) raises:
    _ = _on_host(target, *inputs)
    _vector(target)
    # Separate TensorView values may refer to the same storage. Compare
    # byte distances, since a map may change the element width.
    if target.size():
        var start = UInt(target.tile().ptr_at_offset(Coord(0)))
        comptime for i in range(Xs.length):
            ref x = inputs[i]
            _vector[False](x)
            if x.size():
                var src = UInt(x.tile().ptr_at_offset(Coord(0)))
                # Include gaps when reserving the physical span. Compare
                # element offsets without forming an end pointer.
                var overlap = (
                    (src - start) // UInt(size_of[Scalar[O.dtype]]()) < UInt(target.size())
                    if start <= src else
                    (start - src) // UInt(size_of[Scalar[Xs[i].dtype]]())
                    <= UInt(x.size() - 1) * UInt(max(1, x.stride_at(0)))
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


def _floating_sum[X: TensorLike, F: _TileContribution[X.dtype], *Others: TensorLike](
    x: X, contribute: F, *others: *Others,
) raises -> Scalar[X.dtype]:
    # The contribution can capture a second tile or scalar. All paths
    # use the same contiguous traversal and reassociation contract.
    def launch[gpu: Bool]() raises {imm x, imm contribute} -> Scalar[X.dtype]:
        _vector(x)
        # NuMax can return zero for a nonempty sum on Metal at O0 and
        # for a two-pass sum at O1. Never submit the affected operation.
        comptime if _MetalBelow[gpu, 2]:
            if x.size():
                raise Error("NuMax sum on Metal requires -O2 or -O3")
            return Scalar[X.dtype](0)
        else:
            return _sum[gpu](x, contribute)

    return _execute(_on_host(x, *others), launch)


def _sum[
    X: TensorLike, F: _TileContribution[X.dtype],
    //, gpu: Bool,
](x: X, contribute: F) raises -> Scalar[X.dtype]:
    # Callers check the operation-specific Metal optimization floor.
    # Both numerical maps and already-normalized flags reduce
    # on their context, with one explicit read of the completed total.
    if not x.size():
        return Scalar[X.dtype](0)
    var ctx = x.context()
    var out = Static[X.dtype, 1](ctx)
    reduce_all[monoid="sum", gpu=gpu](
        x.tile(), out.tile(), contribute, x.size(), Optional(ctx)
    )
    return out[0]
