"""Optional numerical jobs over native NuMax storage.

Import indexed here to extend the ordinary FP plan with FloatLike maps.
A mapped result is an owned tensor on the input's context. Keep
inputs alive and unchanged through completion of asynchronous device work.
"""

from std.sys.compile import optimization_level
from std.sys.info import CompilationTarget
from std.sys import has_accelerator, simd_width_of
from std.sys.defines import is_defined
from layout import TensorLayout
from fp.arrays import Plan, indexed
from numax.core.functional import map as _write
from numax.core.rowwise import RowCoord, reduce_all
from numax.core.tensor import Static
from numax.core import FloatLike, Tensor, TensorLike, is_row_major, map_kernel


comptime _Kernel = def[T: FloatLike](T) thin -> T
comptime _Binary = def[T: FloatLike](T, T) thin -> T
comptime _Writable[d: DType, L: TensorLayout] = (
    d.is_floating_point() and L.all_dims_known and is_row_major[Tensor[d, L]]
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


def _on_host[X: TensorLike, *Others: TensorLike](x: X, *others: *Others) raises -> Bool:
    # Resolve residency before borrowing a mutable destination for launch.
    # CPU memory is directly addressable even across distinct CPU contexts.
    var host = x.on_host()
    comptime if Others.length:
        var ctx = x.context()
        comptime for i in range(Others.length):
            if others[i].on_host() != host or (not host and others[i].context() != ctx):
                raise Error("numerical tensors must share a device context")
    return host


# flow composes stages with fixed argument types. Here the same thin
# function must still accept every T, including a width chosen by NuMax.
@inline(.always)
def _then[first: _Kernel, second: _Kernel, T: FloatLike](x: T) -> T:
    return second[T](first[T](x))


@inline(.always)
def _then_binary[first: _Binary, second: _Kernel, T: FloatLike](x: T, y: T) -> T:
    return second[T](first[T](x, y))


@fieldwise_init
struct _Mapped[f: _Kernel](Copyable):
    """A numerical function whose element type and lane width are still open."""

    def map[g: _Kernel](self) -> _Mapped[_then[Self.f, g, ...]]:
        """Compose pure, total, lane-independent functions without allocating."""
        return _Mapped[_then[Self.f, g, ...]]()

    def specialize[T: FloatLike](self) -> type_of(indexed().map[Self.f[T]]()):
        """Bind a concrete element type for standard FP slots and terminals."""
        return indexed().map[Self.f[T]]()

    def run[d: DType](self, x: List[Scalar[d]]) raises -> List[Scalar[d]] where d.is_floating_point():
        """Apply this same job to an ordinary host list."""
        return self.run(Span(x))

    def run[d: DType](self, x: Span[Scalar[d], _]) raises -> List[Scalar[d]] where d.is_floating_point():
        """Use the FP host binding with the actual scalar type of this span."""
        return self.specialize[Scalar[d]]().run(x)

    def run[X: TensorLike](self, x: X) raises -> Tensor[X.dtype, X.LayoutType] where (
        is_row_major[X] and X.dtype.is_floating_point()
    ):
        """Map a contiguous tensor or view into a fresh tensor on its context.

        A GPU launch is queued. Read the result or synchronize the context
        explicitly before releasing owners. No host fallback is allowed.
        """
        def launch[gpu: Bool]() raises {imm x} -> Tensor[X.dtype, X.LayoutType]:
            return map_kernel[Self.f, gpu=gpu](x)

        return _execute(_on_host(x), launch)

    def sum[X: TensorLike](self, x: X) raises -> Scalar[X.dtype] where (
        X.rank == 1 and is_row_major[X] and X.dtype.is_floating_point()
    ):
        """Sum a mapped vector with reassociation. Return one host scalar.

        NuMax applies the transform inside the reduction. No mapped vector
        is allocated. Empty input contributes the additive identity.
        A nonempty Metal sum requires O2 or higher.
        """
        def contribute[w: Int](
            v: SIMD[X.dtype, w], index: RowCoord[1],
        ) {} -> SIMD[X.dtype, w]:
            return Self.f(v)

        def launch[gpu: Bool]() raises {imm x} -> Scalar[X.dtype]:
            if x.size() == 0:
                return Scalar[X.dtype](0)
            # reduce_all takes a flat tile directly. A dynamic view can
            # have the right stride type but a non-unit stride value.
            if x.size() > 1 and x.stride_at(0) != 1:
                raise Error("sum requires a contiguous vector")
            # In the pinned MAX rowwise implementation, Metal can return
            # zero for a nonzero sum at O0 and for multi-pass work at O1.
            comptime if gpu and CompilationTarget.is_macos() and Int(optimization_level) < 2:
                raise Error("NuMax sum on Metal requires -O2 or -O3")
            else:
                var ctx = x.context()
                var out = Static[X.dtype, 1](ctx)
                reduce_all[monoid="sum", gpu=gpu](
                    x.tile(), out.tile(), contribute, x.size(), Optional(ctx)
                )
                return out[0]

        return _execute(_on_host(x), launch)

    def run_into[d: DType, L: TensorLayout](
        self, mut output: Tensor[d, L], x: Tensor[d, L],
    ) raises where _Writable[d, L]:
        """Fill a disjoint static tensor. The call completes before returning."""
        var host = _on_host(x, output)

        def step[w: Int](v: SIMD[d, w]) -> SIMD[d, w]:
            return Self.f(v)

        def launch[gpu: Bool]() raises {imm x, mut output}:
            _write[step, width=simd_width_of[d](), gpu=gpu](x, output)

        _execute(host, launch)


@fieldwise_init
struct _Zipped[f: _Binary](Copyable):
    def map[g: _Kernel](self) -> _Zipped[_then_binary[Self.f, g, ...]]:
        """Apply a further unary operation inside the same NuMax zip."""
        return _Zipped[_then_binary[Self.f, g, ...]]()

    def run_into[d: DType, L: TensorLayout](
        self, mut output: Tensor[d, L], left: Tensor[d, L], right: Tensor[d, L],
    ) raises where _Writable[d, L]:
        """Write an equal-shape zip into a disjoint destination and complete."""
        var host = _on_host(left, right, output)

        def step[w: Int](a: SIMD[d, w], b: SIMD[d, w]) -> SIMD[d, w]:
            return Self.f(a, b)

        def launch[gpu: Bool]() raises {imm left, imm right, mut output}:
            _write[step, width=simd_width_of[d](), gpu=gpu](left, right, output)

        _execute(host, launch)


@fieldwise_init
struct _Bound[f: _Binary, d: DType](Copyable):
    var value: Scalar[Self.d]

    def map[g: _Kernel](self) -> _Bound[_then_binary[Self.f, g, ...], Self.d]:
        """Apply a further unary operation while retaining the bound scalar."""
        return _Bound[_then_binary[Self.f, g, ...], Self.d](self.value)

    def run_into[L: TensorLayout](
        self, mut output: Tensor[Self.d, L], x: Tensor[Self.d, L],
    ) raises where _Writable[Self.d, L]:
        """Broadcast the captured right scalar into a completed dense write."""
        var host = _on_host(x, output)
        var value = self.value

        # NuMax passes the scalar as a separate runtime operand, including
        # in the width-one tail. It never becomes a captured device closure.
        def step[w: Int](v: SIMD[Self.d, w], b: Scalar[Self.d]) -> SIMD[Self.d, w]:
            return Self.f(v, SIMD[Self.d, w](b))

        def launch[gpu: Bool]() raises {imm x, mut output, imm value}:
            _write[step, width=simd_width_of[Self.d](), gpu=gpu](x, output, value)

        _execute(host, launch)


def _require_root[P: AnyType]():
    # The generic function has no concrete Unary.Arg until NuMax picks a
    # width. Never discard a slice, earlier operation or different slot.
    comptime assert P == type_of(indexed()), "numerical jobs start at unmodified slot zero"


trait _Numerical:
    def zip_with[f: _Binary](self, right: type_of(indexed[1]())) -> _Zipped[f]: ...

    def map[d: DType, //, f: _Binary](self, value: Scalar[d]) -> _Bound[f, d]: ...

    def map[f: _Kernel](self) -> _Mapped[f]: ...


__extension Plan(_Numerical):
    def zip_with[f: _Binary](self, right: type_of(indexed[1]())) -> _Zipped[f]:
        """Combine two equal static tensors by position."""
        _require_root[Self]()
        return _Zipped[f]()

    def map[d: DType, //, f: _Binary](self, value: Scalar[d]) -> _Bound[f, d]:
        """Bind the right scalar of a generic numerical function."""
        _require_root[Self]()
        return _Bound[f, d](value)

    def map[f: _Kernel](self) -> _Mapped[f]:
        """Start a type-preserving numerical job on the unmodified input slot."""
        _require_root[Self]()
        return _Mapped[f]()
