"""Optional numerical jobs over native NuMax storage.

Import indexed here to run ordinary FP jobs on tensors. The input context
selects CPU or GPU execution. A generic FloatLike unary map queues device work. Keep
its inputs alive and unchanged through completion. Typed tensor jobs and
guarded selections complete before returning.

Example:
    ```mojo
    from fp.arrays import Above
    from fp.numax import indexed
    from numax.core.tensor import asarray

    var xs: List[Int32] = [-1, 0, 1, 2, 3]
    var positive = indexed().filter(Above(Int32(0)))
    var x = asarray(Span(xs))
    var kept = positive.run(x)
    var expected = positive.run(xs)
    ```
"""

from std.sys import simd_width_of
from ._placement import _on_host, _execute, _floating_sum, _vector, _destination, _Context, _equal_vectors, _layout
from ._binding import _Inputs, _run, _Writer
from ._read import _write as _write_vector
from fp.iteration._sources import _IndexedView
from ._targets import _Targets, _natural, _into
from ._scan import _scan, _Outputs
from fp.arrays._terminals import _Seeded
from fp.arrays._jobs import _Rows, _Summing, _Query, _Counting
from fp.arrays._stages import _StaticFilters
from fp.callables.protocols import Unary
from layout import TensorLayout
from fp.arrays import Plan, indexed
from fp.arrays._plan import _Node
from fp.iteration._properties import _ScalarDType
from std.builtin.rebind import downcast, rebind_var
from numax.core.functional import map as _write
from numax.core.rowwise import RowCoord
from numax.core.tensor import Dynamic, empty_like
from numax.core import FloatLike, Tensor, TensorLike, is_row_major, map_kernel


comptime _Unary = def[T: FloatLike](T) thin -> T
comptime _Binary = def[T: FloatLike](T, T) thin -> T
comptime _Dense[X: TensorLike] = X.dtype.is_floating_point() and is_row_major[X]
# NuMax's completing map takes static Tensor owners of one exact layout.
comptime _Writable[d: DType, L: TensorLayout] = L.all_dims_known and _Dense[Tensor[d, L]]


# flow composes stages with fixed argument types. Here the same thin
# function must still accept every T, including a width chosen by NuMax.
@inline(.always)
def _then_binary[first: _Binary, second: _Unary, T: FloatLike](x: T, y: T) -> T:
    return second[T](first[T](x, y))


# Keep specialization at the FP boundary. A generic producer has no
# concrete result dtype until Mojo binds the actual host input pack.
trait _Specializable(_StaticFilters):
    comptime _Producer[T: FloatLike]: _Node
    comptime _Arity: Int

    def specialize[T: FloatLike](self) -> Plan[Self._Producer[T]]: ...

    # A typed predicate fixes the scalar type of the whole numerical
    # branch. Keep the ordinary filter and its static overloads.
    comptime _Filtered[P: Unary & Copyable]: Movable & Deinitable = Plan[
        Self._Producer[downcast[P.Arg, FloatLike]]
    ]._Filtered[P]

    def filter[P: Unary & Copyable](deinit self, var predicate: P) -> Self._Filtered[P]:
        """Use the predicate's scalar type for a numerical map followed by a guard."""
        return rebind_var[Self._Filtered[P]](self.specialize[downcast[P.Arg, FloatLike]]().filter(predicate^))

    def run_into[d: DType, *Xs: Sized & Movable & Deinitable](
        self, mut output: List[Scalar[d]], *inputs: *Xs,
    ) raises:
        """Write a numerical job into existing disjoint host storage."""
        _host_plan[d, Xs.length](self).run_into(output, *inputs)

    def run_into[d: DType, o: MutOrigin, *Xs: Sized & Movable & Deinitable](
        self, output: Span[Scalar[d], o], *inputs: *Xs,
    ) raises:
        """Use the ordinary FP plan for host writes, preserving all origins."""
        _host_plan[d, Xs.length](self).run_into(output, *inputs)

    def run[d: DType, *Xs: Sized & Movable & Deinitable](
        self, x: List[Scalar[d]], *others: *Xs,
    ) raises -> List[Scalar[d]]:
        """Apply the numerical job to ordinary host inputs."""
        return self.run(Span(x), *others)

    def run[d: DType, *Xs: Sized & Movable & Deinitable](
        self, x: Span[Scalar[d], _], *others: *Xs,
    ) raises -> List[Scalar[d]]:
        """Borrow each input through the FP plan with the actual scalar type."""
        var result = _host_plan[d, Xs.length + 1](self).run(x, *others)
        comptime assert type_of(result) == List[Scalar[d]]
        return rebind_var[List[Scalar[d]]](result^)


# Only element type and arity belong here. Pass storage straight to
# Plan so it owns destination adaptation, validation and all borrows.
def _host_plan[J: _Specializable, //, d: DType, inputs: Int](job: J) -> Plan[J._Producer[Scalar[d]]]:
    comptime assert d.is_floating_point(), "numerical inputs must be floating point"
    comptime assert inputs == J._Arity, "wrong number of numerical inputs"
    return job.specialize[Scalar[d]]()


comptime _First = type_of(indexed())
comptime _Second = type_of(indexed[1]())
comptime _Bare[P: AnyType] = P == _First or P == _Second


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


# A positional vector job may change length. Higher ranks retain every
# extent of the first operand, including runtime and zero dimensions.
comptime _Output[d: DType, X: TensorLike] = (
    Dynamic[d, 1] if X.rank == 1 else Tensor[d, X.LayoutType]
)


# Mojo 1.3 looks up these overloads on the Plan extension itself. Keep
# the same thin entry points on mapped operands. _binary owns both
# operand checks and constructs the only binary representation.
__extension Plan(_Branch):
    def run[*Xs: TensorLike](
        self, *others: *Xs,
    ) raises -> _Output[_Inputs[*Xs].Result[Self.N], Xs[0]]:
        """Return a completed tensor of projected values on the input context.

        For example, `indexed().map[widen]().run(x)` uses the scalar type
        returned by `widen`. Vectors accept positive strides. Higher ranks
        require contiguous row-major inputs of equal shape and a plan
        composed only of inputs, maps and positional zips.
        """
        comptime Out = _Output[_Inputs[*Xs].Result[Self.N], Xs[0]]
        comptime if Xs[0].rank == 1:
            return rebind_var[Out](_natural(self, *others))
        else:
            ref x = others[0]
            _layout[False](x)
            var result = Out(x.tile().layout, x.context())
            self.run_into(result, *others)
            return result^

    def run_into[O: TensorLike, *Xs: TensorLike](self, mut output: O, *inputs: *Xs) raises:
        """Fill a disjoint tensor on the input context.

        With `indexed().map[widen]().run_into(out, x)`, the destination
        element type must match the result of `widen`. The write completes
        before returning. A contiguous vector can have an unused suffix.
        Higher ranks require an exact shape match.
        """
        _destination(output, *inputs)

        def consume[gpu: Bool, V: _IndexedView & Copyable](
            ctx: _Context, view: V,
        ) raises {mut output}:
            _write_vector[gpu](ctx, view, output)

        _run[True](self._producer(), consume, *inputs)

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

    def map[f: _Unary](self) -> _Mapped[f, Self]:
        """Keep a generic operation open until the input type is known."""
        comptime assert _Bare[Self], "expected an unmodified numerical input"
        return _Mapped[f, Self]()


@fieldwise_init
struct _Mapped[kernel: _Unary, Source: _Branch](_Specializable, _Branch, Copyable):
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
    @inline(.always)
    def _apply[T: FloatLike](x: T) -> T:
        # Keep the original input as a borrow, even for a conformer whose
        # copy is observable. Intermediate values live only inside this call.
        comptime if _Bare[Self.Source]:
            return Self.kernel[T](x)
        else:
            return Self.kernel[T](Self.Source._apply[T](x))

    def map[g: _Unary](self) -> _Mapped[g, Self]:
        """Compose pure, total, lane-independent functions without allocating."""
        return _Mapped[g, Self]()

    comptime _Arity = 1
    comptime _Producer[T: FloatLike] = type_of(indexed().map[Self._apply[T]]()).N

    def specialize[T: FloatLike](self) -> Plan[Self._Producer[T]]:
        """Bind a concrete element type for standard FP inputs and terminals."""
        Self._require[_First]()
        return indexed().map[Self._apply[T]]()

    def run[X: TensorLike](self, x: X) raises -> Tensor[X.dtype, X.LayoutType] where _Dense[X]:
        """Map a contiguous tensor or view into a fresh tensor on its context.

        A GPU launch is queued. Read the result or synchronize the context
        explicitly before releasing owners. No host fallback is allowed.
        """
        Self._require[_First]()

        def launch[gpu: Bool]() raises {imm x} -> Tensor[X.dtype, X.LayoutType]:
            return map_kernel[Self._apply, gpu=gpu](x)

        return _execute(_on_host(x), launch)

    def sum(self) -> _FloatingSum[Self.kernel, Self.Source]:
        """Build a reassociated sum for a floating vector, as in `score.sum().run(x)`."""
        Self._require[_First]()
        return _FloatingSum[Self.kernel, Self.Source]()

    def sum[X: TensorLike](self, x: X) raises -> Scalar[X.dtype] where X.rank == 1 and _Dense[X]:
        """Sum a mapped vector with reassociation. Return one host scalar.

        NuMax applies the transform inside the reduction. No mapped vector
        is allocated. Empty input contributes the additive identity.
        A nonempty Metal sum requires O2 or higher.
        """
        return self.sum().run(x)

    def run_into[d: DType, L: TensorLayout](
        self, mut output: Tensor[d, L], x: Tensor[d, L],
    ) raises where _Writable[d, L]:
        """Fill a disjoint static tensor. The call completes before returning."""
        Self._require[_First]()
        var host = _on_host(x, output)

        def step[w: Int](v: SIMD[d, w]) -> SIMD[d, w]:
            return Self._apply(v)

        def launch[gpu: Bool]() raises {imm x, mut output}:
            _write[step, width=simd_width_of[d](), gpu=gpu](x, output)

        _execute(host, launch)


@fieldwise_init
struct _FloatingSum[f: _Unary, Source: _Branch](Copyable):
    def run[X: TensorLike](self, x: X) raises -> Scalar[X.dtype] where X.rank == 1 and _Dense[X]:
        """Complete the mapped floating sum and return one host scalar."""
        var total = Scalar[X.dtype](0)
        self._reduce(total, x)
        return total

    def run_into[O: TensorLike, X: TensorLike](self, mut out: O, x: X) raises where X.rank == 1 and _Dense[X]:
        """Complete the sum in a disjoint one-element tensor on the input context."""
        self._reduce(out, x)

    def _reduce[O: AnyType, X: TensorLike](self, mut out: O, x: X) raises:
        def contribute[w: Int](
            v: SIMD[X.dtype, w], index: RowCoord[1],
        ) {} -> SIMD[X.dtype, w]:
            return _Mapped[Self.f, Self.Source]._apply(v)

        _floating_sum(out, x, contribute)


# A zip keeps both inputs open. Binding the second operand stores exactly
# one scalar. Both forms compose the same binary function until NuMax
# chooses its width. Its native steps take a full vector or one scalar.
@fieldwise_init
struct _BinaryMap[kernel: _Binary, Capture: Copyable & Deinitable](_Specializable, Copyable):
    var value: Self.Capture

    def map[g: _Unary](self) -> _BinaryMap[_then_binary[Self.kernel, g, ...], Self.Capture]:
        """Compose inside the binary traversal and retain any right scalar."""
        return _BinaryMap[_then_binary[Self.kernel, g, ...], Self.Capture](self.value.copy())

    def sum(self) -> _BinarySum[Self.kernel, Self.Capture]:
        """Sum numerical pairs or a broadcast without storing a mapped vector.

        Use `paired.sum().run(left, right)` for equal-length floating
        vectors or `scaled.sum().run(x)` for a bound scalar.
        """
        return _BinarySum[Self.kernel, Self.Capture](self.value.copy())

    comptime _Zip = Self.Capture == NoneType
    comptime _Arity = 2 if Self._Zip else 1
    comptime _Scalar[T: FloatLike] = Scalar[_ScalarDType[T]]
    comptime _Producer[T: FloatLike] = (
        type_of(indexed().zip_with[Self.kernel[T]](indexed[1]())).N
        if Self._Zip
        else type_of(indexed().map[Self.kernel[Self._Scalar[T]]](Self._Scalar[T](0))).N
    )

    def specialize[T: FloatLike](self) -> Plan[Self._Producer[T]]:
        """Use a normal FP zip or the existing scalar stage for this type."""
        comptime if Self._Zip:
            return rebind_var[Plan[Self._Producer[T]]](indexed().zip_with[Self.kernel[T]](indexed[1]()))
        else:
            comptime assert Self.Capture == T, "scalar and input must have the same type"
            comptime U = Self._Scalar[T]
            comptime assert T == U, "specialize a scalar capture at its scalar type"
            return rebind_var[Plan[Self._Producer[T]]](indexed().map[Self.kernel[U]](rebind[U](self.value)))

    def run[d: DType, L: TensorLayout](
        self, left: Tensor[d, L], right: Tensor[d, L],
    ) raises -> Tensor[d, L] where Self._Zip and _Writable[d, L]:
        """Complete an equal-shape numerical zip in new storage on the input context."""
        _ = _on_host(left, right)
        var result = empty_like(left)
        self.run_into(result, left, right)
        return result^

    def run[d: DType, L: TensorLayout](
        self, x: Tensor[d, L],
    ) raises -> Tensor[d, L] where Self.Capture == Scalar[d] and _Writable[d, L]:
        """Complete a scalar broadcast in new storage on the input context."""
        var result = empty_like(x)
        self.run_into(result, x)
        return result^

    # NuMax's completing numerical map needs a static layout. At a
    # runtime length, specialize once and reuse the typed vector walk.
    def run[X: TensorLike, Y: TensorLike](self, left: X, right: Y) raises -> Dynamic[X.dtype, 1] where (
        Self._Zip and _Dense[X] and _Dense[Y] and X.dtype == Y.dtype
        and X.rank == 1 and Y.rank == 1
        and not (X.LayoutType.all_dims_known and Y.LayoutType.all_dims_known)
    ):
        """Complete a numerical zip when either vector has a runtime length."""
        _equal_vectors(left, right)
        return rebind_var[Dynamic[X.dtype, 1]](self.specialize[Scalar[X.dtype]]().run(left, right))

    def run[X: TensorLike](self, x: X) raises -> Dynamic[X.dtype, 1] where (
        Self.Capture == Scalar[X.dtype] and _Dense[X] and X.rank == 1
        and not X.LayoutType.all_dims_known
    ):
        """Complete a scalar broadcast on a vector of runtime length."""
        return rebind_var[Dynamic[X.dtype, 1]](self.specialize[Scalar[X.dtype]]().run(x))

    def run_into[d: DType, L: TensorLayout](
        self, mut output: Tensor[d, L], left: Tensor[d, L], right: Tensor[d, L],
    ) raises where Self._Zip and _Writable[d, L]:
        """Write an equal-shape zip into a disjoint destination and complete."""
        var host = _on_host(left, right, output)

        def step[w: Int](a: SIMD[d, w], b: SIMD[d, w]) -> SIMD[d, w]:
            return Self.kernel(a, b)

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
            return Self.kernel(v, SIMD[d, w](b))

        def launch[gpu: Bool]() raises {imm x, mut output, imm value}:
            _write[step, width=simd_width_of[d](), gpu=gpu](x, output, value)

        _execute(host, launch)


@fieldwise_init
struct _BinarySum[kernel: _Binary, Capture: Copyable & Deinitable](Copyable):
    var value: Self.Capture

    def run[X: TensorLike, Y: TensorLike](self, left: X, right: Y) raises -> Scalar[X.dtype] where (
        Self.Capture == NoneType and _Dense[X] and _Dense[Y]
        and X.rank == 1 and Y.rank == 1 and X.dtype == Y.dtype
    ):
        """Reduce two floating vectors on their shared context."""
        var total = Scalar[X.dtype](0)
        self._reduce(total, left, right)
        return total

    def run_into[O: TensorLike, X: TensorLike, Y: TensorLike](self, mut out: O, left: X, right: Y) raises where (
        Self.Capture == NoneType and _Dense[X] and _Dense[Y]
        and X.rank == 1 and Y.rank == 1 and X.dtype == Y.dtype
    ):
        """Complete the sum in a disjoint one-element tensor on the input context."""
        self._reduce(out, left, right)

    def _reduce[O: AnyType, X: TensorLike, Y: TensorLike](self, mut out: O, left: X, right: Y) raises:
        _vector(right)
        _equal_vectors(left, right)
        comptime assert X.dtype == Y.dtype
        var rhs = right.tile_as[X.dtype]()

        # As in NuMax dot, the coordinate is global even in a tail
        # tile. Only the first pass reads the original operands.
        @inline(.always)
        def contribute[w: Int](
            v: SIMD[X.dtype, w], index: RowCoord[1],
        ) {var rhs} -> SIMD[X.dtype, w]:
            return Self.kernel(v, rhs.load[w](index))

        _floating_sum(out, left, contribute, right)

    def run[X: TensorLike](self, x: X) raises -> Scalar[X.dtype] where (
        Self.Capture == Scalar[X.dtype] and _Dense[X] and X.rank == 1
    ):
        """Reduce a floating vector with the captured right scalar."""
        var total = Scalar[X.dtype](0)
        self._reduce(total, x)
        return total

    def run_into[O: TensorLike, X: TensorLike](self, mut out: O, x: X) raises where (
        Self.Capture == Scalar[X.dtype] and _Dense[X] and X.rank == 1
    ):
        """Complete the sum in a disjoint one-element tensor on the input context."""
        self._reduce(out, x)

    def _reduce[O: AnyType, X: TensorLike](self, mut out: O, x: X) raises:
        var value = rebind[Scalar[X.dtype]](self.value)

        @inline(.always)
        def contribute[w: Int](
            v: SIMD[X.dtype, w], index: RowCoord[1],
        ) {var value} -> SIMD[X.dtype, w]:
            return Self.kernel(v, SIMD[X.dtype, w](value))

        _floating_sum(out, x, contribute)


__extension _Rows:
    def run_into[O: TensorLike, *Xs: TensorLike](self, mut output: O, *inputs: *Xs) raises where (
        conforms_to(Self.R._Consumer[_Targets[Self.N, *Xs]], _Writer)
    ):
        """Write a reduction or row fold into a disjoint vector and complete."""
        _ = _into(self, output, *inputs)

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.R._Consumer[
        _Targets[Self.N, *Xs]
    ].Out where (
        not conforms_to(Self.R, _Seeded)
    ):
        """Complete an ordered reduction, row fold or prefix over vector inputs.

        A reduction returns a host scalar. A row fold returns one tensor
        with a scalar per row and requires `-O3` on Metal. For a prefix,
        unpack the tensors with `var (totals, values) = job.run(x)`.
        """
        return rebind_var[Self.R._Consumer[_Targets[Self.N, *Xs]].Out](_natural(self, *inputs))

    def run[S: TensorLike, *Xs: TensorLike](
        self, seeds: S, *inputs: *Xs,
    ) raises -> _Outputs[downcast[Self.R, _Seeded]] where (
        conforms_to(Self.R, _Seeded)
    ):
        """Complete each row from its seed and return final states and emissions.

        Use `var (final, values) = job.run(seeds, x)` with one seed per row.
        Keep seeds contiguous. Inputs can have positive strides and must
        share the seeds' placement. Empty rows keep their seed.
        Reverse scans preserve emission positions.
        Nonempty scans on Metal require `-O3`.
        """
        return _scan(self._producer(), rebind[downcast[Self.R, _Seeded]](self.request), seeds, *inputs)


__extension _Summing:
    def run_into[O: TensorLike, *Xs: TensorLike](self, mut output: O, *inputs: *Xs) raises:
        """Write the exact total to a disjoint one-element tensor and complete."""
        _ = _into(self, output, *inputs)

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Scalar[_Inputs[*Xs].Result[Self.N]]:
        """Return an exact integral total with `indexed().sum().run(x)`.

        Every subset sum must fit the projected dtype. An empty vector gives zero.
        """
        return _natural(self, *inputs)


__extension _Query:
    def run_into[O: TensorLike, *Xs: TensorLike](self, mut output: O, *inputs: *Xs) raises -> Int:
        """Write matches in order and return their count. Reserve one slot per input position."""
        return _into(self, output, *inputs)

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Dynamic[_ScalarDType[Self.F.Out], 1]:
        """Project matching positions in order into a completed tensor.

        For `indexed().filter[positive]().map[ratio]().run(x)`, only
        positive entries reach `ratio`. The result stays on the input context.
        """
        return _natural(self, *inputs)


__extension _Counting:
    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Int:
        """Count matches without evaluating the final projection.

        Use `query^.count().run(x)` for a host Int. Counting a plain input
        reads only its length. On Metal a nonempty guarded count requires
        at least `-O1`, or `-O2` for 65,536 or more inputs.
        """
        return rebind_var[Int](_natural(self, *inputs))
