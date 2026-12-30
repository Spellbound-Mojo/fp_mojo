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
from fp.arrays._plan import _Node
from fp.iteration._properties import _ScalarDType
from std.builtin.rebind import rebind_var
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


# Keep specialization at the FP boundary. A generic producer has no
# concrete result dtype until Mojo binds the actual host input pack.
trait _Host:
    comptime _Producer[T: FloatLike]: _Node
    comptime _Arity: Int

    def specialize[T: FloatLike](self) -> Plan[Self._Producer[T]]: ...

    @staticmethod
    def _check[d: DType, inputs: Int]():
        comptime assert d.is_floating_point(), "numerical inputs must be floating point"
        comptime assert inputs == Self._Arity, "wrong number of numerical inputs"

    def run_into[d: DType, *Xs: Sized & Movable & Deinitable](
        self, mut output: List[Scalar[d]], *inputs: *Xs,
    ) raises:
        """Write a numerical job into existing disjoint host storage."""
        self.run_into(Span(output), *inputs)

    def run_into[d: DType, o: MutOrigin, *Xs: Sized & Movable & Deinitable](
        self, output: Span[Scalar[d], o], *inputs: *Xs,
    ) raises:
        """Use the ordinary FP plan for host writes, preserving all origins."""
        Self._check[d, Xs.length]()
        self.specialize[Scalar[d]]().run_into(output, *inputs)

    def run[d: DType, *Xs: Sized & Movable & Deinitable](
        self, x: List[Scalar[d]], *others: *Xs,
    ) raises -> List[Scalar[d]]:
        """Apply the numerical job to ordinary host inputs."""
        return self.run(Span(x), *others)

    def run[d: DType, *Xs: Sized & Movable & Deinitable](
        self, x: Span[Scalar[d], _], *others: *Xs,
    ) raises -> List[Scalar[d]]:
        """Borrow each input through the FP plan with the actual scalar type."""
        Self._check[d, Xs.length + 1]()
        var result = self.specialize[Scalar[d]]().run(x, *others)
        comptime assert type_of(result) == List[Scalar[d]]
        return rebind_var[List[Scalar[d]]](result^)


comptime _First = type_of(indexed())
comptime _Second = type_of(indexed[1]())


# An input stays identified by its original position through unary maps.
# A zip closes over the two static computations, never tensor owners.
trait _Branch:
    @staticmethod
    def _require[Root: AnyType](): ...

    @staticmethod
    def _apply[T: FloatLike](x: T) -> T: ...


def _binary[L: _Branch, R: _Branch, f: _Binary, C: Copyable & Deinitable](
    var capture: C,
) -> _BinaryMap[_pair[L, R, f, ...], C]:
    L._require[_First]()
    R._require[_Second]()
    return _BinaryMap[_pair[L, R, f, ...], C](capture^)


@inline(.always)
def _pair[L: _Branch, R: _Branch, f: _Binary, T: FloatLike](x: T, y: T) -> T:
    return f[T](L._apply[T](x), R._apply[T](y))


# Mojo 1.3 only exposes methods explicitly defined on the Plan extension.
# Both receivers forward to _binary for input checks and composition.
trait _Numerical(_Branch):
    def zip_with[R: _Branch, //, combine: _Binary](
        self, right: R,
    ) -> _BinaryMap[_pair[Self, R, combine, ...], NoneType]: ...

    def map[d: DType, //, combine: _Binary](
        self, value: Scalar[d],
    ) -> _BinaryMap[_pair[Self, _Second, combine, ...], Scalar[d]]: ...

    def map[f: _Kernel](self) -> _Mapped[f, Self]: ...


__extension Plan(_Numerical):
    @staticmethod
    def _require[Root: AnyType]():
        comptime assert Self == Root, "unexpected numerical input"

    @staticmethod
    def _apply[T: FloatLike](x: T) -> T:
        return x.copy()

    def zip_with[R: _Branch, //, combine: _Binary](
        self, right: R,
    ) -> _BinaryMap[_pair[Self, R, combine, ...], NoneType]:
        return _binary[Self, R, combine, NoneType](None)

    def map[d: DType, //, combine: _Binary](
        self, value: Scalar[d],
    ) -> _BinaryMap[_pair[Self, _Second, combine, ...], Scalar[d]]:
        return _binary[Self, _Second, combine, Scalar[d]](value)

    def map[f: _Kernel](self) -> _Mapped[f, Self]:
        """Keep a generic operation open until the input type is known."""
        comptime assert Self == _First or Self == _Second, "expected an unmodified numerical input"
        return _Mapped[f, Self]()


@fieldwise_init
struct _Mapped[f: _Kernel, Source: _Branch](_Host, _Branch, Copyable):
    """A numerical function whose element type and lane width are still open."""

    @staticmethod
    def _require[Root: AnyType]():
        Self.Source._require[Root]()

    def zip_with[R: _Branch, //, combine: _Binary](
        self, right: R,
    ) -> _BinaryMap[_pair[Self, R, combine, ...], NoneType]:
        return _binary[Self, R, combine, NoneType](None)

    def map[d: DType, //, combine: _Binary](
        self, value: Scalar[d],
    ) -> _BinaryMap[_pair[Self, _Second, combine, ...], Scalar[d]]:
        return _binary[Self, _Second, combine, Scalar[d]](value)

    @staticmethod
    def _apply[T: FloatLike](x: T) -> T:
        return Self.f[T](x)

    def map[g: _Kernel](self) -> _Mapped[_then[Self.f, g, ...], Self.Source]:
        """Compose pure, total, lane-independent functions without allocating."""
        return _Mapped[_then[Self.f, g, ...], Self.Source]()

    comptime _Arity = 1
    comptime _Producer[T: FloatLike] = type_of(indexed().map[Self.f[T]]()).N

    def specialize[T: FloatLike](self) -> Plan[Self._Producer[T]]:
        """Bind a concrete element type for standard FP inputs and terminals."""
        Self._require[_First]()
        return indexed().map[Self.f[T]]()

    def run[X: TensorLike](self, x: X) raises -> Tensor[X.dtype, X.LayoutType] where (
        is_row_major[X] and X.dtype.is_floating_point()
    ):
        """Map a contiguous tensor or view into a fresh tensor on its context.

        A GPU launch is queued. Read the result or synchronize the context
        explicitly before releasing owners. No host fallback is allowed.
        """
        Self._require[_First]()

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
        Self._require[_First]()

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
        Self._require[_First]()
        var host = _on_host(x, output)

        def step[w: Int](v: SIMD[d, w]) -> SIMD[d, w]:
            return Self.f(v)

        def launch[gpu: Bool]() raises {imm x, mut output}:
            _write[step, width=simd_width_of[d](), gpu=gpu](x, output)

        _execute(host, launch)


# A zip keeps both inputs open. Binding the second operand stores exactly
# one scalar. Both forms compose the same binary function until NuMax
# chooses its width. Its native steps take a full vector or one scalar.
@fieldwise_init
struct _BinaryMap[f: _Binary, Capture: Copyable & Deinitable](_Host, Copyable):
    var value: Self.Capture

    def map[g: _Kernel](self) -> _BinaryMap[_then_binary[Self.f, g, ...], Self.Capture]:
        """Compose inside the binary traversal and retain any right scalar."""
        return _BinaryMap[_then_binary[Self.f, g, ...], Self.Capture](self.value.copy())

    comptime _Arity = 2 if Self.Capture == NoneType else 1
    comptime _Scalar[T: FloatLike] = Scalar[_ScalarDType[T]]
    comptime _Producer[T: FloatLike] = (
        type_of(indexed().zip_with[Self.f[T]](indexed[1]())).N
        if Self.Capture == NoneType else type_of(indexed().map[Self.f[Self._Scalar[T]]](Self._Scalar[T](0))).N
    )

    def specialize[T: FloatLike](self) -> Plan[Self._Producer[T]]:
        """Use a normal FP zip or the existing scalar stage for this type."""
        comptime if Self.Capture == NoneType:
            return rebind_var[Plan[Self._Producer[T]]](indexed().zip_with[Self.f[T]](indexed[1]()))
        else:
            comptime assert Self.Capture == T, "scalar and input must have the same type"
            comptime U = Self._Scalar[T]
            comptime assert T == U, "specialize a scalar capture at its scalar type"
            return rebind_var[Plan[Self._Producer[T]]](indexed().map[Self.f[U]](rebind[U](self.value)))

    def run_into[d: DType, L: TensorLayout](
        self, mut output: Tensor[d, L], left: Tensor[d, L], right: Tensor[d, L],
    ) raises where Self.Capture == NoneType and _Writable[d, L]:
        """Write an equal-shape zip into a disjoint destination and complete."""
        var host = _on_host(left, right, output)

        def step[w: Int](a: SIMD[d, w], b: SIMD[d, w]) -> SIMD[d, w]:
            return Self.f(a, b)

        def launch[gpu: Bool]() raises {imm left, imm right, mut output}:
            _write[step, width=simd_width_of[d](), gpu=gpu](left, right, output)

        _execute(host, launch)

    def run_into[d: DType, L: TensorLayout](
        self, mut output: Tensor[d, L], x: Tensor[d, L],
    ) raises where Self.Capture == Scalar[d] and _Writable[d, L]:
        """Broadcast the captured right scalar into a completed dense write."""
        var host = _on_host(x, output)
        var value = rebind[Scalar[d]](self.value)

        # NuMax passes the scalar as a separate runtime operand, including
        # in the width-one tail. It never becomes a captured device closure.
        def step[w: Int](v: SIMD[d, w], b: Scalar[d]) -> SIMD[d, w]:
            return Self.f(v, SIMD[d, w](b))

        def launch[gpu: Bool]() raises {imm x, mut output, imm value}:
            _write[step, width=simd_width_of[d](), gpu=gpu](x, output, value)

        _execute(host, launch)
