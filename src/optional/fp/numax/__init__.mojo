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
from ._matrix import _factor, _online, _variance, _correct
from ._matrix import _Dims, _matrix, _statistic, _check_statistic, _RowShape, _Answer
from ._placement import _MetalBelow, _on_host, _execute, _floating, _vector, _destination, _disjoint, _Context, _equal_vectors, _layout, _shape
from ._binding import _axis_shape, _extents, _FromColumns, _Inputs, _Resident, _run, _Along, _Writer, _resume, _Action
from ._results import _ValueForm, _Storage, _Buffer, _Cell, _Fields, _Arms, _FoldStorage, _vector_layout
from ._placement import _linear, _scalar_destination
from fp.arrays._terminals import _require_slots, _Conditional, _Payload
from fp.iteration._sources import _IndexedView
from fp.iteration.consumers import Fold, _StructuredFold, _ResultForm
from fp.algebra._parallel import ParallelMonoid
from ._ordered import _PrefixWriter, _Winner, _require_fold
from ._targets import _Found, _presence, _lookup, _winner, _Retained, _resident, _apply, _Targets, _natural, _Length, _render, _Dense as _DenseWriter, _DenseOutput
from ._shapes import _edit, _Change, _Shape, _AlongFold, _AlongOrder, _AlongStatistic
from ._segments import _Segments, _Packed, _RunLengths, _Grouping, _Expansion
from ._selection import _matches, _selected
from ._scan import _scan, _Outputs, _Allocate, _Supplied, _seeded, _ReadSeed, _uniform
from fp.arrays._terminals import _Seeded, _Recurrence, _FoldRows
from fp.arrays._jobs import _Whole, _Terminal, _Completed, _SelectedScan, _Forked, _Rows, _Summing, _Query, _Counting, _Truth, _Match, _Pick, _Endpoint, _Empty, _Extreme, _Partition, _Cut, _MaybeTotal, _when_present, _Following
from fp.arrays._terminals import _Indicator, _indicator, _Logical
from fp.arrays._stages import _Fluent, stage as _stage
from fp.callables.protocols import Unary, Binary
from layout import TensorLayout
from fp.arrays import Above, Plan, indexed
from fp.arrays._plan import ArrayJob, _Input, _Node, _Zip, _Map
from fp.iteration._properties import _ScalarDType
from std.builtin.rebind import downcast, rebind_var
from numax.core.functional import map as _write
from numax.core.rowwise import RowCoord
from numax.core.tensor import Dynamic, empty_dyn, empty_like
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
trait _Specializable(_Fluent, Copyable):
    comptime _Producer[T: FloatLike]: _Node
    comptime _Arity: Int
    comptime _Capture: AnyType = NoneType

    def _reduce[op: StaticString, O: AnyType, X: TensorLike, *Ys: TensorLike](
        self, mut out: O, x: X, *others: *Ys,
    ) raises: ...

    def specialize[T: FloatLike](self) -> Plan[Self._Producer[T]]: ...

    # The next typed stage fixes the scalar type for the entire branch.
    # Static functions and bound parameters use the ordinary fluent adapters.
    comptime _Typed[F: Unary & Copyable] = Plan[Self._Producer[downcast[F.Arg, FloatLike]]]
    comptime _Mapped[F: Unary & Copyable]: Movable & Deinitable = Self._Typed[F]._Mapped[F]
    comptime _Filtered[P: Unary & Copyable]: Movable & Deinitable = Self._Typed[P]._Filtered[P]

    def map[F: Unary & Copyable](deinit self, var stage: F) -> Self._Mapped[F]:
        """Bind a numerical producer to the input type of a typed map."""
        return rebind_var[Self._Mapped[F]](self.specialize[downcast[F.Arg, FloatLike]]().map(stage^))

    def filter[P: Unary & Copyable](deinit self, var predicate: P) -> Self._Filtered[P]:
        """Use the predicate's scalar type for a numerical map followed by a guard."""
        return rebind_var[Self._Filtered[P]](self.specialize[downcast[P.Arg, FloatLike]]().filter(predicate^))

    def sum(self) -> _Floating[Self, "sum"]:
        """Sum a mapped vector, zip or broadcast without storing the mapped values."""
        comptime if conforms_to(Self, _Branch):
            downcast[Self, _Branch]._require[_First]()
        return _Floating[Self, "sum"](self.copy())

    def sum(self, axis: Int) -> _Inferred[Self, "sum", True]:
        """Infer the scalar type from a matrix and sum along the requested axis."""
        return _Inferred[Self, "sum", True](self.copy(), axis)

    def mean(self) -> _Inferred[Self, "mean", False]:
        """Compute a nonempty floating vector's mean using NuMax's Welford reduction."""
        return _Inferred[Self, "mean", False](self.copy(), 0)

    def mean(self, axis: Int) -> _Inferred[Self, "mean", True]:
        """Compute a resident mean for each nonempty matrix row (1) or column (0)."""
        return _Inferred[Self, "mean", True](self.copy(), axis)

    def mean_variance(self, axis: Int, ddof: Int = 0) -> _Inferred[Self, "mean", True, True]:
        """Return resident means and variances together for a floating matrix.

        Use `mean_variance(axis=1, ddof=1).run(x)` for sample variances
        within rows. Supply finite values and a nonnegative correction
        smaller than the number of observations in each slice.
        """
        return _Inferred[Self, "mean", True, True](self.copy(), axis, ddof)

    def product(self) -> _Floating[Self, "prod"]:
        """Multiply numerical contributions directly in the NuMax vector reduction."""
        return _Floating[Self, "prod"](self.copy())

    def product(self, axis: Int) -> _Inferred[Self, "prod", True]:
        """Infer the numerical producer type and compute its product on each matrix slice."""
        return _Inferred[Self, "prod", True](self.copy(), axis)

    def minimum(self) -> _Inferred[Self, "min", False]:
        """Infer the numerical producer type and compute its minimum on a floating vector."""
        return _Inferred[Self, "min", False](self.copy(), 0)

    def minimum(self, axis: Int) -> _Inferred[Self, "min", True]:
        """Infer the numerical producer type and compute its minimum on each matrix slice."""
        return _Inferred[Self, "min", True](self.copy(), axis)

    def maximum(self) -> _Inferred[Self, "max", False]:
        """Infer the numerical producer type and compute its maximum on a floating vector."""
        return _Inferred[Self, "max", False](self.copy(), 0)

    def maximum(self, axis: Int) -> _Inferred[Self, "max", True]:
        """Infer the numerical producer type and compute its maximum on each matrix slice."""
        return _Inferred[Self, "max", True](self.copy(), axis)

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


comptime _NumericalInputs[J: _Specializable, X: TensorLike, *Ys: TensorLike] = (
    J._Arity == 1 + Ys.length and _Dense[X]
    and (J._Capture == NoneType or J._Capture == Scalar[X.dtype])
    and (Ys.length == 0 or (_Dense[Ys[0]] and Ys[0].rank == X.rank and X.dtype == Ys[0].dtype))
)


comptime _Runtime[X: TensorLike, *Ys: TensorLike] = (
    not X.LayoutType.all_dims_known or (Ys.length == 1 and not Ys[0].LayoutType.all_dims_known)
)


comptime _RuntimeWrite[J: _Specializable, O: TensorLike, X: TensorLike, *Ys: TensorLike] = (
    _NumericalInputs[J, X, *Ys] and O.dtype == X.dtype and O.rank == X.rank
    and (_Runtime[X, *Ys] or not O.LayoutType.all_dims_known)
)


# Binding a generic numerical operation fixes its scalar type, but does
# not turn a numerical zip into a shortest-input positional zip.
def _numerical[J: _Specializable, X: TensorLike, *Ys: TensorLike](
    job: J, x: X, *others: *Ys,
) raises -> Plan[J._Producer[Scalar[X.dtype]]]:
    # Typed matrix jobs already check every dimension before a write
    # or reduction. Typed vector zips, in contrast, accept unequal lengths.
    comptime if Ys.length == 1 and X.rank == 1:
        _equal_vectors(x, others[0])
    return job.specialize[Scalar[X.dtype]]()


def _numerical_into[J: _Specializable, O: TensorLike, X: TensorLike, *Ys: TensorLike](
    job: J, mut output: O, x: X, *others: *Ys,
) raises:
    _shape(output, x)
    _numerical(job, x, *others).run_into(output, x, *others)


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
comptime _PlanOutput[N: _Node, *Xs: TensorLike] = _DenseOutput[Plan[N], *Xs]


comptime _Output[d: DType, X: TensorLike] = (
    Dynamic[d, 1] if X.rank == 1 else Tensor[d, X.LayoutType]
)


def _check_output[N: _Node, O: TensorLike, *Xs: TensorLike](node: N, target: O, *inputs: *Xs) raises:
    comptime if not N._changed:
        _destination[N._across[1]](target, *inputs)
    else:
        _layout[True](target)
        _ = _on_host(target, *inputs)
        _disjoint(target, *inputs)
        comptime assert O.rank == (1 if N._flat else Xs[0].rank), "expected equal tensor ranks"
        comptime if O.rank > 1:
            def check[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm target}:
                var dims = _extents[O.rank](view)
                comptime for i in range(O.rank):
                    if target.dim_at(i) != Int(dims[i].value()):
                        raise Error("expected equal tensor shapes")

            _run[True](node, check, *inputs)
        else:
            comptime for i in range(Xs.length):
                _layout[False](inputs[i])


comptime _OutputAction[J: ArrayJob, *Xs: TensorLike] = downcast[J._Default[_Targets[J._Parent, *Xs]], _Writer]


def _validate[J: ArrayJob, O: TensorLike, *Xs: TensorLike](job: J, target: O, *inputs: *Xs) raises:
    _check_output(job._producer(), target, *inputs)
    comptime if _OutputAction[J, *Xs].exact:
        _scalar_destination(target)


def _write_to[J: ArrayJob, D: _Buffer, *Xs: TensorLike](
    job: J, dst: D, capacity: Int, *inputs: *Xs,
) raises -> Int:
    comptime A = _OutputAction[J, *Xs]
    var action = rebind_var[A](job._natural[_Targets[J._Parent, *Xs]]())

    def consume[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm} -> Int:
        comptime if _Conditional[A.Value]:
            comptime Result = _Arms[A.Value, D]
            return action.write[gpu, V, Result](ctx, view, capacity, Result(dst))
        else:
            return action.write[gpu, V, D](ctx, view, capacity, dst)

    return _run[conforms_to(A, _DenseWriter)](job._producer(), consume, *inputs)


# The arity belongs to the native signature. All writers consume the
# same borrowed buffer after validation of the last sibling finishes.
def _into[J: ArrayJob, O: TensorLike, *Xs: TensorLike](job: J, mut out: O, *inputs: *Xs) raises -> Int:
    _validate(job, out, *inputs)
    return _write_to(job, _Cell(_linear(out)), out.size(), *inputs)


def _pair_capacity[J: ArrayJob, A: TensorLike, B: TensorLike, *Xs: TensorLike](
    job: J, a: A, b: B, *inputs: *Xs,
) raises -> Int:
    _validate(job, a, *inputs)
    _validate(job, b, *inputs)
    _disjoint(a, b)
    return min(a.size(), b.size())


def _into[J: ArrayJob, A: TensorLike, B: TensorLike, *Xs: TensorLike](
    job: J, mut out: Tuple[A, B], *inputs: *Xs,
) raises -> Int:
    var n = _pair_capacity(job, out[0], out[1], *inputs)
    return _write_to(job, _Fields(_Cell(_linear(out[0])), _Cell(_linear(out[1]))), n, *inputs)


def _into[J: ArrayJob, A: TensorLike, B: TensorLike, C: TensorLike, *Xs: TensorLike](
    job: J, mut out: Tuple[A, B, C], *inputs: *Xs,
) raises -> Int:
    var n = _pair_capacity(job, out[1], out[2], *inputs)
    _validate(job, out[0], *inputs)
    _disjoint(out[0], out[1], out[2])
    var arms = _Fields(_Cell(_linear(out[1])), _Cell(_linear(out[2])))
    var dst = _Fields(_Cell(_linear(out[0])), arms)
    return _write_to(job, dst, min(n, out[0].size()), *inputs)


@fieldwise_init
struct _Across[N: _Node]:
    var plan: Plan[Self.N]
    var axis: Int

    def _parts(deinit self) -> Tuple[Plan[Self.N], Int]:
        return (self.plan^, self.axis)


__extension Plan:
    def columns[T: Movable & Deinitable](deinit self) -> Plan[_FromColumns[T, Self.N._slot]]:
        """Read adjacent inputs as one pair, Optional or Result.

        Use `indexed().columns[Optional[Int32]]().map[f]().run(flags, xs)`.
        For a Result pass success flags, values and errors in that order.
        Columns must have equal shapes. An Int32 flag of zero selects the
        absent or error branch. Use `indexed[1]()` to start at slot one.
        """
        comptime assert Self.N == _Input[Self.N._slot], "bind columns before transforming the input"
        return Plan(_FromColumns[T, Self.N._slot]())

    def broadcast(deinit self, axis: Int) -> _Across[Self.N]:
        """Repeat the retained coordinates along the indicated axis.

        Use `indexed[1]().broadcast(axis=1)` for one value per row,
        or axis zero for one value per column. A flat vector has one
        element or one per retained position. Shaped operands may omit
        the repeated axis or set its extent to one. Other dimensions
        must match or have extent one.
        """
        return _Across(self^, axis)

    def zip_with[
        A: Movable & Deinitable, B: Movable & Deinitable, Y: Movable & Deinitable,
        R: _Node, //, f: def(var A, var B) thin -> Y,
    ](deinit self, var other: _Across[R]) -> Plan[_Zip[Self.N, _Along[R], type_of(_stage[f]())]]:
        """Use a typed binary function with an axis broadcast."""
        return self^.zip_with(other^, _stage[f]())

    def zip_with[R: _Node, F: Binary & Copyable](
        deinit self, var other: _Across[R], var stage: F,
    ) -> Plan[_Zip[Self.N, _Along[R], F]]:
        """Use a typed binary stage with an axis broadcast."""
        comptime assert Self.N._slot == 0 and R._slot == 1, "axis broadcast requires a matrix in slot 0 and a vector in slot 1"
        var (right, axis) = other^._parts()
        return self^.zip_with(Plan(_Along(right^._take(), axis)), stage^)


# Mojo 1.3 looks up these overloads on the Plan extension itself. Keep
# the same thin entry points on mapped operands. _binary owns both
# operand checks and constructs the only binary representation.
__extension Plan(_Branch):
    def run[*Xs: TensorLike](
        self, *others: *Xs,
    ) raises -> _PlanOutput[Self.N, *Xs]:
        """Return a completed tensor of projected values on the input context.

        For example, `indexed().map[widen]().run(x)` uses the scalar type
        returned by `widen`. A map returning a native pair produces
        two separate tensors. Inputs accept positive strides. Padded
        matrices may need a resident gather. Ordinary multidimensional
        zips require matching shapes.
        """
        return _render(self, *others)

    def run_into[O: TensorLike, *Xs: TensorLike](self, mut output: O, *inputs: *Xs) raises:
        """Fill a disjoint tensor on the input context.

        With `indexed().map[widen]().run_into(out, x)`, the destination
        element type must match the result of `widen`. The write completes
        before returning. A contiguous vector can have an unused suffix.
        Higher ranks require an exact shape match.
        """
        _ = _into(self, output, *inputs)

    def run_into[A: TensorLike, B: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B], *inputs: *Xs,
    ) raises:
        """Write a mapped pair or an optional scalar into two disjoint columns.

        Use `var out = (left^, right^)` then `indexed().map[parts]().run_into(out, x)`.
        An optional writes an Int32 presence flag and its scalar payload.
        Each column must match its scalar result. Both columns must have
        enough room and be disjoint from each other and all inputs.
        """
        _ = _into(self, output, *inputs)

    def run_into[A: TensorLike, B: TensorLike, C: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B, C], *inputs: *Xs,
    ) raises:
        """Write a Result into disjoint success flags, values and errors.

        Use `indexed().map[route]().run_into(columns, x)` with an Int32
        flag column. Only the indicated payload is meaningful.
        """
        _ = _into(self, output, *inputs)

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
struct _Mapped[kernel: _Unary, Source: _Branch](_Specializable, _Branch):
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

    def sum[X: TensorLike](self, x: X) raises -> Scalar[X.dtype] where X.rank == 1 and _Dense[X]:
        """Sum a mapped vector with reassociation. Return one host scalar.

        NuMax applies the transform inside the reduction. No mapped vector
        is allocated. Empty input contributes the additive identity.
        A nonempty Metal sum requires O2 or higher.
        """
        return self.sum().run(x)

    def run_into[O: TensorLike, X: TensorLike](
        self, mut output: O, x: X,
    ) raises where _RuntimeWrite[Self, O, X]:
        """Complete a numerical write at runtime extents on the input context."""
        _numerical_into(self, output, x)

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

    def _reduce[op: StaticString, O: AnyType, X: TensorLike, *Ys: TensorLike](
        self, mut out: O, x: X, *others: *Ys,
    ) raises:
        Self._require[_First]()
        comptime assert Ys.length == 0
        def contribute[w: Int](
            v: SIMD[X.dtype, w], index: RowCoord[1],
        ) {} -> SIMD[X.dtype, w]:
            return Self._apply(v)

        _floating[op](out, x, contribute)


# A zip keeps both inputs open. Binding the second operand stores exactly
# one scalar. Both forms compose the same binary function until NuMax
# chooses its width. Its native steps take a full vector or one scalar.
@fieldwise_init
struct _BinaryMap[kernel: _Binary, Capture: Copyable & Deinitable](_Specializable):
    var value: Self.Capture

    def map[g: _Unary](self) -> _BinaryMap[_then_binary[Self.kernel, g, ...], Self.Capture]:
        """Compose inside the binary traversal and retain any right scalar."""
        return _BinaryMap[_then_binary[Self.kernel, g, ...], Self.Capture](self.value.copy())

    comptime _Capture = Self.Capture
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

    # NuMax's completing map takes static owners of one layout. At
    # runtime extents, keep the same named operands and use typed reads.
    def run[X: TensorLike, Y: TensorLike](self, left: X, right: Y) raises -> _Output[X.dtype, X] where (
        _NumericalInputs[Self, X, Y] and _Runtime[X, Y]
    ):
        """Complete a numerical zip with equal shapes at runtime."""
        var plan = _numerical(self, left, right)
        return rebind_var[_Output[X.dtype, X]](plan.run(left, right))

    def run[X: TensorLike](self, x: X) raises -> _Output[X.dtype, X] where (
        _NumericalInputs[Self, X] and _Runtime[X]
    ):
        """Complete a scalar broadcast at runtime extents."""
        return rebind_var[_Output[X.dtype, X]](_numerical(self, x).run(x))

    def run_into[O: TensorLike, X: TensorLike, Y: TensorLike](
        self, mut output: O, left: X, right: Y,
    ) raises where _RuntimeWrite[Self, O, X, Y]:
        """Complete an equal-shape zip into a disjoint destination."""
        _numerical_into(self, output, left, right)

    def run_into[O: TensorLike, X: TensorLike](
        self, mut output: O, x: X,
    ) raises where _RuntimeWrite[Self, O, X]:
        """Complete a numerical write at runtime extents on the input context."""
        _numerical_into(self, output, x)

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

    def _reduce[op: StaticString, O: AnyType, X: TensorLike, *Ys: TensorLike](
        self, mut out: O, x: X, *others: *Ys,
    ) raises:
        # NuMax requires a register-passable capture, either a tile or
        # a scalar. Only the tile form needs the global tail coordinate.
        comptime if Self._Zip:
            comptime assert Ys.length == 1 and X.dtype == Ys[0].dtype
            ref right = others[0]
            _vector(right)
            _equal_vectors(x, right)
            var rhs = right.tile_as[X.dtype]()

            @inline(.always)
            def contribute[w: Int](v: SIMD[X.dtype, w], index: RowCoord[1]) {var rhs} -> SIMD[X.dtype, w]:
                return Self.kernel(v, rhs.load[w](index))

            _floating[op](out, x, contribute, right)
        else:
            comptime assert Ys.length == 0 and Self.Capture == Scalar[X.dtype]
            var value = rebind[Scalar[X.dtype]](self.value)

            @inline(.always)
            def broadcast[w: Int](v: SIMD[X.dtype, w], index: RowCoord[1]) {var value} -> SIMD[X.dtype, w]:
                return Self.kernel(v, SIMD[X.dtype, w](value))

            _floating[op](out, x, broadcast)


comptime _VectorInputs[J: _Specializable, X: TensorLike, *Ys: TensorLike] = (
    X.rank == 1 and _NumericalInputs[J, X, *Ys]
)


@fieldwise_init
struct _Floating[J: _Specializable, op: StaticString](Copyable):
    var producer: Self.J

    # Keep the native x= and left=/right= signatures. Both forms share
    # the same reduction and destination checks on the producer.
    def run[X: TensorLike](self, x: X) raises -> Scalar[X.dtype] where _VectorInputs[Self.J, X]:
        """Complete a mapped floating reduction and return one host scalar."""
        return self._result(x)

    def run[X: TensorLike, Y: TensorLike](self, left: X, right: Y) raises -> Scalar[X.dtype] where (
        _VectorInputs[Self.J, X, Y]
    ):
        """Complete a zipped floating reduction and return one host scalar."""
        return self._result(left, right)

    def run_resident[X: TensorLike, *Ys: TensorLike](
        self, x: X, *others: *Ys,
    ) raises -> Dynamic[X.dtype, 1] where _VectorInputs[Self.J, X, *Ys]:
        """Keep a numerical total on the input context with `job.run_resident(x)`."""
        var result = empty_dyn[X.dtype, 1](1, ctx=x.context())
        self.producer._reduce[Self.op](result, x, *others)
        return result^

    def _result[X: TensorLike, *Ys: TensorLike](self, x: X, *others: *Ys) raises -> Scalar[X.dtype]:
        var total = Scalar[X.dtype](0)
        self.producer._reduce[Self.op](total, x, *others)
        return total

    def run_into[O: TensorLike, X: TensorLike](self, mut out: O, x: X) raises where _VectorInputs[Self.J, X]:
        """Complete the reduction in a disjoint one-element tensor on the input context."""
        self.producer._reduce[Self.op](out, x)

    def run_into[O: TensorLike, X: TensorLike, Y: TensorLike](
        self, mut out: O, left: X, right: Y,
    ) raises where _VectorInputs[Self.J, X, Y]:
        """Complete the zipped reduction in a disjoint one-element tensor."""
        self.producer._reduce[Self.op](out, left, right)


# Mojo 1.3 looks up methods on this extension, not inherited defaults
# from an extension trait. These constructors and the numerical ones
# above share the same request after the input type is bound.
__extension Plan:
    def mean(deinit self) -> _Statistic[Self.N, "mean", False]:
        """Compute a nonempty floating vector's mean using NuMax's Welford reduction."""
        return _Statistic[Self.N, "mean", False](self^, 0)

    def mean(deinit self, axis: Int) -> _Statistic[Self.N, "mean", True]:
        """Compute a resident mean for each nonempty matrix row (1) or column (0)."""
        return _Statistic[Self.N, "mean", True](self^, axis)

    def mean_variance(deinit self, axis: Int, ddof: Int = 0) -> _Statistic[Self.N, "mean", True, True]:
        """Return resident means and variances together for a floating matrix.

        Use `mean_variance(axis=1, ddof=1).run(x)` for sample variances
        within rows. Supply finite values and a nonnegative correction
        smaller than the number of observations in each slice.
        """
        return _Statistic[Self.N, "mean", True, True](self^, axis, ddof)

    def product(deinit self) -> _Statistic[Self.N, "prod", False]:
        """Multiply a floating vector with reassociation. An empty vector gives one."""
        return _Statistic[Self.N, "prod", False](self^, 0)

    def product(deinit self, axis: Int) -> _Statistic[Self.N, "prod", True]:
        """Multiply each matrix row (1) or column (0). Empty slices give one."""
        return _Statistic[Self.N, "prod", True](self^, axis)

    def minimum(deinit self) -> _Statistic[Self.N, "min", False]:
        """Return the smallest value in a nonempty floating vector without NaNs."""
        return _Statistic[Self.N, "min", False](self^, 0)

    def minimum(deinit self, axis: Int) -> _Statistic[Self.N, "min", True]:
        """Return the minimum of each nonempty floating slice without NaNs."""
        return _Statistic[Self.N, "min", True](self^, axis)

    def maximum(deinit self) -> _Statistic[Self.N, "max", False]:
        """Return the largest value in a nonempty floating vector without NaNs."""
        return _Statistic[Self.N, "max", False](self^, 0)

    def maximum(deinit self, axis: Int) -> _Statistic[Self.N, "max", True]:
        """Return the maximum of each nonempty floating slice without NaNs."""
        return _Statistic[Self.N, "max", True](self^, axis)


# A numerical branch has no concrete node until the tensor binds its
# scalar type. Keep the same shape validation as an ordinary numerical run.
struct _Inferred[J: _Specializable, op: StaticString, along: Bool, paired: Bool = False]:
    var job: Self.J
    var axis: Int
    var ddof: Int

    def __init__(out self, var job: Self.J, axis: Int, ddof: Int = 0):
        self.job = job^
        self.axis = axis
        self.ddof = ddof

    def _request[X: TensorLike, *Ys: TensorLike](self, x: X, *others: *Ys) raises -> _Statistic[
        Self.J._Producer[Scalar[X.dtype]], Self.op, Self.along, Self.paired
    ]:
        var plan = _numerical(self.job, x, *others)
        return _Statistic[type_of(plan).N, Self.op, Self.along, Self.paired](plan^, self.axis, self.ddof)

    def run[X: TensorLike, *Ys: TensorLike](self, x: X, *others: *Ys) raises -> _Answer[
        Self.paired, Self.along, X.dtype
    ] where _NumericalInputs[Self.J, X, *Ys]:
        """Bind the input scalar type, then complete the requested reduction."""
        return rebind_var[_Answer[Self.paired, Self.along, X.dtype]](self._request(x, *others).run(x, *others))

    def run_resident[X: TensorLike, *Ys: TensorLike](self, x: X, *others: *Ys) raises -> Dynamic[X.dtype, 1] where (
        not Self.along and _NumericalInputs[Self.J, X, *Ys]
    ):
        """Keep a vector statistic on its context with `job.run_resident(x)`."""
        return rebind_var[Dynamic[X.dtype, 1]](self._request(x, *others).run_resident(x, *others))


struct _Statistic[N: _Node, op: StaticString, along: Bool, paired: Bool = False]:
    var plan: Plan[Self.N]
    var axis: Int
    var ddof: Int

    def __init__(out self, var plan: Plan[Self.N], axis: Int, ddof: Int = 0):
        self.plan = plan^
        self.axis = axis
        self.ddof = ddof

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> _Answer[
        Self.paired, Self.along, _Inputs[*Xs].Result[Self.N]
    ]:
        """Complete a vector or axis reduction on the input context."""
        comptime Out = _Answer[Self.paired, Self.along, _Inputs[*Xs].Result[Self.N]]
        comptime if Self.along:
            comptime assert Self.N._pointwise, "matrix sums must preserve input positions"
            comptime if Plan[Self.N] != _First or not is_row_major[Xs[0]]:
                var source = self.plan._producer().copy()
                var job = _AlongStatistic[type_of(source), Self.op, Self.paired](source^, self.axis, self.ddof)
                return rebind_var[Out](job.run(*inputs))

        var shape: _RowShape
        comptime if Self.along:
            shape = _matrix[False](self.axis, *inputs)
        else:
            comptime for i in range(Xs.length):
                _vector(inputs[i])
            # A slice, zip or different input slot can change the extent.
            # Only an unsafe Metal build needs it before the projection.
            comptime if _MetalBelow[True, 2] and Plan[Self.N] != _First:
                shape = _RowShape(1, _apply[False](self.plan._producer(), _Length(), *inputs))
            else:
                shape = _RowShape(1, inputs[0].size())

        def launch[gpu: Bool]() raises {imm} -> Out:
            _check_statistic[Self.op, gpu, Self.paired](shape, self.ddof)
            comptime if Plan[Self.N] == _First:
                return rebind_var[Out](_statistic[Self.op, Self.along, gpu, Self.paired](inputs[0], self.axis, shape, self.ddof))
            else:
                comptime Values = Dynamic[_Inputs[*Xs].Result[Self.N], 1]
                var x = rebind_var[Values](self.plan.run(*inputs))
                return rebind_var[Out](_statistic[Self.op, False, gpu, Self.paired](x, self.axis, shape, self.ddof))

        return _execute(_on_host(*inputs), launch)

    def run_resident[*Xs: TensorLike](self, *inputs: *Xs) raises -> Dynamic[_Inputs[*Xs].Result[Self.N], 1] where (
        not Self.along
    ):
        """Keep one answer on the input context with `indexed().mean().run_resident(x)`."""
        # NuMax's axis statistics retain the result and correct infinite
        # extrema. Its TensorView requires mutable storage. Write the
        # projection directly in one-row order without weakening a borrow.
        from ._read import _materialize
        from ._results import _ValueForm, _Storage
        from layout import row_major
        from std.utils.coord import Coord
        comptime d = _Inputs[*Xs].Result[Self.N]
        comptime assert d.is_floating_point(), "expected dense floating values"

        def finish[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm} -> Dynamic[d, 1]:
            var shape = _RowShape(1, len(view))
            _check_statistic[Self.op, gpu, False](shape, self.ddof)
            var layout = row_major(Coord(Int64(1), Int64(len(view))))
            var row = rebind_var[Dynamic[d, 2]](_materialize[gpu, _Storage[V.Element]](ctx, view, layout))
            return _statistic[Self.op, True, gpu, False](row, 1, shape, self.ddof)

        return _run[False](self.plan._producer(), finish, *inputs)


__extension Plan:
    def sum(deinit self, axis: Int) -> _Statistic[Self.N, "sum", True]:
        """Sum a tensor along one axis.

        Use `indexed().sum(axis=1).run(x)` to return one value per row.
        The result is a completed vector on the input context. NuMax can
        regroup terms. For integers every partial sum must fit. A typed
        map or zip first produces a resident matrix. Nonempty Metal sums
        require at least `-O1`.
        """
        return _Statistic[Self.N, "sum", True](self^, axis)


comptime _MatrixFold[N: _Node, C: Fold, make: def() thin -> C, parallel: AnyType] = _AlongFold[
    N, C, make, parallel
]


# The first match stops the consumer. The last keeps replacing it.
# The same optional result also describes an empty slice.
@fieldwise_init
struct _Edge[T: Copyable & Deinitable, last: Bool](Fold, _StructuredFold):
    comptime Input = Self.T
    comptime Out = Tuple[Int32, Self.Input]
    comptime _Form[M: _ResultForm] = M.Pair[M.Leaf[Int32], _ValueForm[Self.Input, M]]
    comptime Acc = Optional[Self.Input]

    def start(mut self) -> Self.Acc:
        return None

    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return Self.last or not acc

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) -> Self.Acc:
        return Optional(item.copy())

    def finish(deinit self, var acc: Self.Acc) -> Self.Out:
        if acc:
            return (Int32(1), acc.take())
        return (Int32(0), rebind_var[Self.T](_Storage[Self.T].blank()))

    @staticmethod
    def make() -> Self:
        return Self()


__extension _Segments:
    def find[p: def(var Self.T) thin -> Bool](self) raises -> _Found[Self.T]:
        """Use `var (present, values) = packed.find[positive]()` to read the first match per segment."""
        def accept(x: Self.T) -> Bool:
            return p(x.copy())

        def make() -> type_of(_Edge[Self.T, False]().filter(accept)):
            return _Edge[Self.T, False]().filter(accept)

        return rebind_var[_Found[Self.T]](self.fold[make]())


@fieldwise_init
struct _AxisEdge[N: _Node, last: Bool, Payload: Movable & Deinitable = Never]:
    var plan: Plan[Self.N]
    var axis: Int
    comptime Item[T: Movable & Deinitable] = T if Self.Payload == Never else Self.Payload

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> _Found[Self.Item[_Inputs[*Xs].Element[Self.N]]]:
        """Return a presence flag and payload columns for each slice."""
        comptime T = Self.Item[_Inputs[*Xs].Element[Self.N]]
        comptime E = _Edge[downcast[T, Copyable & Deinitable], Self.last]
        var job = Plan(self.plan._producer().copy()).fold_rows[E.make](axis=self.axis)
        return rebind_var[_Found[T]](job.run(*inputs))


__extension Plan:
    def first(deinit self, axis: Int) -> _AxisEdge[Self.N, False]:
        """Read the first value in each slice with `indexed().first(axis=0).run(x)`."""
        return _AxisEdge[Self.N, False](self^, axis)

    def last(deinit self, axis: Int) -> _AxisEdge[Self.N, True]:
        """Read the last value in each slice with `indexed().last(axis=1).run(x)`."""
        return _AxisEdge[Self.N, True](self^, axis)


__extension _Query:
    def compact(deinit self, axis: Int) -> _Packed[Self.N, Self.P, Self.F]:
        """Pack accepted values per slice, retaining empty segments.

        Use `var packed = query.compact(axis=1).run(x)` and then
        `packed.fold[total]()`. The packed vector and exclusive ends
        remain on the input context. Sizing the vector needs a count.
        """
        return _Packed(self^._resolved(), axis)

    def first(deinit self, axis: Int) -> _AxisEdge[Self._Items, False, Self.Item]:
        """Find the first match per slice with `query.first(axis=1).run(x)`."""
        return _AxisEdge[Self._Items, False, Self.Item](self^._items(), axis)

    def last(deinit self, axis: Int) -> _AxisEdge[Self._Items, True, Self.Item]:
        """Find the last match per slice with `query.last(axis=0).run(x)`."""
        return _AxisEdge[Self._Items, True, Self.Item](self^._items(), axis)


comptime _MatrixOrdered[N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, prefixes: Bool = True] = _AlongOrder[
    N, P, reverse, exclusive, prefixes
]


@fieldwise_init
struct _MatrixScan[N: _Node, R: _Seeded]:
    var node: Self.N
    var axis: Int

    def run_into[A: TensorLike, B: TensorLike, S: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B], seeds: S, *inputs: *Xs,
    ) raises:
        """Use `job.run_into(outputs, seeds, x)` with a final-state vector and a matching emission tensor."""
        var shape = _axis_shape(self.node, self.axis, *inputs)
        _scan_into[True, Self.R](self.node, shape, output, seeds, *inputs)

    def run[S: TensorLike, *Xs: TensorLike](
        self, seeds: S, *inputs: *Xs,
    ) raises -> _Outputs[Self.R, Xs[0].rank]:
        """Scan each matrix row with its own seed and preserve emission coordinates."""
        var shape = _axis_shape(self.node, self.axis, *inputs)
        return _scan[True, Self.R](self.node, shape, seeds, _Allocate(), *inputs)

    def run[A: TensorLike, B: TensorLike, *Xs: TensorLike](
        self, seeds: Tuple[A, B], *inputs: *Xs,
    ) raises -> _Outputs[Self.R, Xs[0].rank]:
        """Seed each pair or Optional from columns with `job.run(seeds, x)`."""
        var shape = _axis_shape(self.node, self.axis, *inputs)
        return _scan[True, Self.R](self.node, shape, seeds, _Allocate(), *inputs)

    def run[A: TensorLike, B: TensorLike, C: TensorLike, *Xs: TensorLike](
        self, seeds: Tuple[A, B, C], *inputs: *Xs,
    ) raises -> _Outputs[Self.R, Xs[0].rank]:
        """Pass Result seeds as `job.run((ok, values, errors), x)`."""
        var shape = _axis_shape(self.node, self.axis, *inputs)
        return _scan[True, Self.R](self.node, shape, seeds, _Allocate(), *inputs)


# Stable selection defines the population, including the denominator.
# The completed temporary has the input context and just the accepted size.
@fieldwise_init
struct _SelectedStatistic[N: _Node, P: Unary & Copyable, F: Unary & Copyable, op: StaticString]:
    var query: _Query[Self.N, Self.P, Self.F]

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Scalar[_ScalarDType[Self.F.Out]]:
        """Reduce the accepted floating values and return one host scalar."""
        return self._reduce[False](*inputs)

    def run_resident[*Xs: TensorLike](self, *inputs: *Xs) raises -> Dynamic[_ScalarDType[Self.F.Out], 1]:
        """Keep a statistic over accepted values with `query.mean().run_resident(x)`."""
        return self._reduce[True](*inputs)

    def _reduce[resident: Bool, *Xs: TensorLike](self, *inputs: *Xs) raises -> _Answer[
        False, resident, _ScalarDType[Self.F.Out]
    ]:
        comptime Out = _Answer[False, resident, _ScalarDType[Self.F.Out]]
        var matches = self.query._vector_result(*inputs)
        comptime if Self.op == "sum":
            comptime assert _ScalarDType[Self.F.Out].is_floating_point()
            var total = indexed().map[_First._apply[...]]().sum()
            comptime if resident:
                return rebind_var[Out](total.run_resident(matches))
            else:
                return rebind_var[Out](total._result(matches))
        else:
            var request = _Statistic[_First.N, Self.op, False](indexed(), 0)
            comptime if resident:
                return rebind_var[Out](request.run_resident(matches))
            else:
                return rebind_var[Out](request.run(matches))


@fieldwise_init
struct _Population[N: _Node, P: Unary & Copyable, F: Unary & Copyable, op: StaticString, paired: Bool = False]:
    var query: _Query[Self.N, Self.P, Self.F]
    var axis: Int
    var ddof: Int
    comptime d = _ScalarDType[Self.F.Out]
    comptime Out = _Answer[Self.paired, True, Self.d]

    def _query(self) -> _Query[Self.N, Self.P, Self.F]:
        return _Query(self.query.parent.copy(), self.query.predicate.copy(), self.query.projection.copy())

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.Out:
        """Require a valid population in every slice before reducing accepted values."""
        comptime assert Self.d.is_floating_point()
        var shape = _axis_shape(self.query.parent, self.axis, *inputs)
        if _on_host(*inputs):
            _check_statistic[Self.op, False, Self.paired](shape, self.ddof)
        else:
            comptime if Self.op == "mean":
                _require_fold[True]()
            _check_statistic[Self.op, True, Self.paired](shape, self.ddof)
        # One collective Boolean is read to report invalid slices. Neither
        # counts nor floating answers are copied to the host.
        var sizes = self._query().count(self.axis).run(*inputs)
        var correction = Int32(self.ddof) if shape.rows else Int32(0)
        if not indexed().all(Above(correction)).run(sizes):
            raise Error("statistic requires more than ddof accepted values per slice")

        comptime if Self.op == "mean":
            var (means, m2) = self._query().fold_rows[_online[Self.d]](axis=self.axis).run(*inputs)
            comptime if Self.paired:
                var denominator = indexed[1]().map[_correct](correction)
                var divide = indexed().zip_with[_variance[Self.d]](denominator^)
                return rebind_var[Self.Out]((means^, divide.run(m2, sizes)))
            else:
                return rebind_var[Self.Out](means^)
        else:
            var items = self._query()._items().map[_factor[Self.d, Self.op]]()
            var request = _Statistic[type_of(items).N, Self.op, True](items^, self.axis)
            return rebind_var[Self.Out](request.run(*inputs))


__extension _Query:
    def minimum(deinit self, axis: Int) -> _Population[Self.N, Self.P, Self.F, "min"]:
        """Use `query.minimum(axis=1).run(x)` for the least accepted float in each row."""
        return _Population[Self.N, Self.P, Self.F, "min"](self^._resolved(), axis, 0)

    def maximum(deinit self, axis: Int) -> _Population[Self.N, Self.P, Self.F, "max"]:
        """Use `query.maximum(axis=0).run(x)` for the greatest accepted float per column."""
        return _Population[Self.N, Self.P, Self.F, "max"](self^._resolved(), axis, 0)

    def mean(deinit self, axis: Int) -> _Population[Self.N, Self.P, Self.F, "mean"]:
        """Use `query.mean(axis=1).run(x)` for a mean over each nonempty selection."""
        return _Population[Self.N, Self.P, Self.F, "mean"](self^._resolved(), axis, 0)

    def mean_variance(deinit self, axis: Int, ddof: Int = 0) -> _Population[Self.N, Self.P, Self.F, "mean", True]:
        """Use `query.mean_variance(axis=0, ddof=1).run(x)` for sample variances.

        Every slice needs more than `ddof` accepted values. The job reads
        one validity flag and uses MAX's Welford state. Metal requires `-O3`.
        """
        return _Population[Self.N, Self.P, Self.F, "mean", True](self^._resolved(), axis, ddof)

    def sum(deinit self) -> _SelectedStatistic[Self.N, Self.P, Self.F, "sum"] where Self._Sum.dtype.is_floating_point():
        """Sum accepted floating values, returning zero when none match."""
        return _SelectedStatistic[Self.N, Self.P, Self.F, "sum"](self^._resolved())

    def product(deinit self) -> _SelectedStatistic[Self.N, Self.P, Self.F, "prod"]:
        """Multiply accepted floating values, returning one when none match."""
        return _SelectedStatistic[Self.N, Self.P, Self.F, "prod"](self^._resolved())

    def mean(deinit self) -> _SelectedStatistic[Self.N, Self.P, Self.F, "mean"]:
        """Average accepted floating values. An empty selection raises."""
        return _SelectedStatistic[Self.N, Self.P, Self.F, "mean"](self^._resolved())

    def minimum(deinit self) -> _SelectedStatistic[Self.N, Self.P, Self.F, "min"]:
        """Return the least accepted floating value. An empty selection raises."""
        return _SelectedStatistic[Self.N, Self.P, Self.F, "min"](self^._resolved())

    def maximum(deinit self) -> _SelectedStatistic[Self.N, Self.P, Self.F, "max"]:
        """Return the greatest accepted floating value. An empty selection raises."""
        return _SelectedStatistic[Self.N, Self.P, Self.F, "max"](self^._resolved())

    def combine_all[M: ParallelMonoid](deinit self, axis: Int) -> _MatrixOrdered[
        Self._Terms[M], M, False, False, False
    ]:
        """Combine matches along an axis, substituting the identity for each miss."""
        return self^._contributions[M]().combine_all[M](axis)

    def count(deinit self, axis: Int) -> _Statistic[
        _Map[Self.N, _Indicator[Self.P]], "count", True
    ]:
        """Count matches by row (1) or column (0) without the final projection.

        Use `indexed().filter(positive).count(axis=1).run(x)` for one
        resident Int32 count per row. The reduced extent must fit Int32.
        """
        Self._check_membership()
        var flags = Plan(self.parent^).map(_indicator(self.predicate^))
        return _Statistic[type_of(flags).N, "count", True](flags^, axis)

    def sum(deinit self, axis: Int) -> _Statistic[
        _Map[Self._Items, type_of(_stage[_factor[Self._Sum.dtype, "sum"]]())], "sum", True
    ]:
        """Sum accepted scalars along an axis, using zero for each miss.

        Use `indexed().filter(positive).map[ratio]().sum(axis=1).run(x)`.
        Integer partial sums must fit. Floating additions may regroup.
        """
        return self^._items().map[_factor[Self._Sum.dtype, "sum"]]().sum(axis)

    def product(deinit self, axis: Int) -> _Statistic[
        _Map[Self._Items, type_of(_stage[_factor[Self._Sum.dtype, "prod"]]())], "prod", True
    ]:
        """Multiply accepted floats with `query.product(axis=0).run(x)`. Empty slices give one."""
        return self^._items().map[_factor[Self._Sum.dtype, "prod"]]().product(axis)

    def prefix[M: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](
        deinit self, *, axis: Int = 1,
    ) -> _MatrixOrdered[Self._Terms[M], M, reverse, exclusive]:
        """Keep the matrix shape and use the monoid identity at every miss.

        Use `indexed().filter(positive).prefix[Add]().run(x)` to return
        one total per row and a prefix at every input position. Pass
        `axis=0` for a prefix down each column.
        """
        return self^._contributions[M]().prefix[M, reverse, exclusive](axis=axis)

    def scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        //, step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool = False,
    ](deinit self, *, axis: Int = 1) -> _MatrixScan[Self._Items, _Recurrence[C, X, Y, step, reverse]]:
        """Scan the original positions, passing an absent Optional for each miss.

        For `indexed().filter(positive).scan[step]().run(seeds, x)`,
        the step chooses both the next carry and the emission on a miss.
        A rejected position never reaches the final projection. Pass
        `axis=0` for one seed per column.
        """
        return self^._items().scan[step, reverse](axis=axis)

    def fold_rows[C: Fold, //, make_consumer: def() thin -> C, parallel: AnyType = NoneType](
        deinit self, *, axis: Int = 1,
    ) -> _MatrixFold[Self._Items, C, make_consumer, parallel]:
        """Feed each matrix row's matches to a fresh consumer without packing them.

        Use `indexed().filter(positive).fold_rows[first_two]().run(x)`.
        Pass `axis=0` for a fresh consumer per column. Metal requires `-O3`.
        """
        return self^._items().fold_rows[make_consumer, parallel](axis=axis)


comptime _AxisTruth[N: _Node, P: Unary & Copyable, some: Bool] = _MatrixOrdered[
    _Map[N, _Indicator[P]], _Logical[some], False, False, False
]


__extension Plan:
    def any[A: Movable & Deinitable, //, p: def(var A) thin -> Bool](
        deinit self, axis: Int,
    ) -> _AxisTruth[Self.N, type_of(_stage[p]()), True]:
        """Return a resident Int32 flag per row (1) or column (0) indicating whether at least one item matches.

        Use `indexed().any[positive](axis=1).run(x)` with a pure total predicate.
        """
        return self^.any(_stage[p](), axis)

    def any[P: Unary & Copyable](
        deinit self, var predicate: P, axis: Int,
    ) -> _AxisTruth[Self.N, P, True]:
        """Test a reusable predicate along an axis, returning one zero or one per slice."""
        return self^.map(_indicator(predicate^)).combine_all[_Logical[True]](axis)

    def all[A: Movable & Deinitable, //, p: def(var A) thin -> Bool](
        deinit self, axis: Int,
    ) -> _AxisTruth[Self.N, type_of(_stage[p]()), False]:
        """Return a resident Int32 flag per row (1) or column (0) indicating whether every item matches.

        Use `indexed().all[positive](axis=1).run(x)` with a pure total predicate.
        """
        return self^.all(_stage[p](), axis)

    def all[P: Unary & Copyable](
        deinit self, var predicate: P, axis: Int,
    ) -> _AxisTruth[Self.N, P, False]:
        """Test a reusable predicate along an axis, returning one zero or one per slice."""
        return self^.map(_indicator(predicate^)).combine_all[_Logical[False]](axis)

    def combine_all[M: ParallelMonoid](deinit self, axis: Int) -> _MatrixOrdered[
        Self.N, M, False, False, False
    ]:
        """Return one ordered total per row (1) or column (0).

        With `indexed().combine_all[First](axis=0).run(x)`, the monoid
        sees each column from top to bottom. Empty slices give its identity.
        """
        return _MatrixOrdered[Self.N, M, False, False, False](self^._take(), axis)

    def fold_rows[C: Fold, //, make_consumer: def() thin -> C, parallel: AnyType = NoneType](
        deinit self, *, axis: Int = 1,
    ) -> _MatrixFold[Self.N, C, make_consumer, parallel]:
        """Fold each row (axis 1) or column (axis 0) of a matrix.

        Use `indexed().fold_rows[total]().run(x)` with a pure, non-raising
        factory returning a fresh consumer. Each row stops independently
        and produces one scalar per leaf. With `parallel=Add`, a matching
        scalar monoid fold may regroup inputs. The factory and stages
        must be pure and repeatable. Metal requires `-O3`.
        """
        _FoldRows[C, make_consumer, parallel]._check()
        return _MatrixFold[Self.N, C, make_consumer, parallel](self^._take(), axis)

    def prefix[P: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](
        deinit self, *, axis: Int = 1,
    ) -> _MatrixOrdered[Self.N, P, reverse, exclusive]:
        """Compute an ordered prefix along each row (axis 1) or column (axis 0).

        Unpack `var (totals, values) = indexed().prefix[Add]().run(x)`.
        Each total belongs to one slice. Values keep the matrix shape even
        with `reverse=True` or `exclusive=True`.
        """
        return _MatrixOrdered[Self.N, P, reverse, exclusive](self^._take(), axis)

    def scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        //, step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool = False,
    ](deinit self, *, axis: Int = 1) -> _MatrixScan[Self.N, _Recurrence[C, X, Y, step, reverse]]:
        """Scan each row (axis 1) or column (axis 0) of a contiguous matrix.

        Use `indexed().scan[step]().run(seeds, x)` to return final carries
        and the matrix of emissions. Supply one seed per slice. Nonempty
        scans on Metal require `-O3`. Reverse scans retain coordinates.
        """
        return _MatrixScan[Self.N, _Recurrence[C, X, Y, step, reverse]](self^._take(), axis)


# Totals and emissions have independent capacities. Both must be
# disjoint from all inputs and from each other, including for scans.
def _check_ranges[N: _Node, A: TensorLike, B: TensorLike, *Xs: TensorLike](
    node: N, totals: A, values: B, *inputs: *Xs,
) raises:
    _vector(totals)
    _ = _on_host(totals, *inputs)
    _disjoint(totals, values, *inputs)
    _check_output(node, values, *inputs)


def _scan_into[
    matrix: Bool, R: _Seeded, N: _Node, A: TensorLike, B: TensorLike, S: TensorLike, *Xs: TensorLike,
](node: N, shape: _RowShape, mut out: Tuple[A, B], seeds: S, *inputs: *Xs) raises:
    _check_ranges(node, out[0], out[1], *inputs)
    _disjoint(out[0], seeds)
    _disjoint(out[1], seeds)
    _require_slots(shape.rows, out[0].size())
    var n = out[1].size()
    var storage = _Supplied(_Cell(_linear(out[0])), _Cell(_linear(out[1])), n)
    _ = _scan[matrix, R](node, shape, seeds, storage, *inputs)


def _prefix_into[J: ArrayJob, A: TensorLike, B: TensorLike, *Xs: TensorLike](
    job: J, mut output: Tuple[A, B], *inputs: *Xs,
) raises:
    _check_ranges(job._producer(), output[0], output[1], *inputs)
    var action = job._natural[_Targets[J._Parent, *Xs]]()
    comptime P = downcast[type_of(action), _PrefixWriter]

    def fill[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm action, mut output}:
        var rows = output[0].size()
        var n = output[1].size()
        var totals = _Cell(_linear(output[0]))
        var dst = _Cell(_linear(output[1]))
        rebind[P](action).write_both[gpu, V, type_of(totals), type_of(dst)](ctx, view, totals, dst, rows, n)

    _run[False](job._producer(), fill, *inputs)


__extension _Rows:
    def run_resident[*Xs: TensorLike](self, *inputs: *Xs) raises -> _Retained[Self, *Xs].Stored where (
        conforms_to(Self.R._Consumer[_Targets[Self.N, *Xs]], _Resident)
    ):
        """Keep a reduction on the input context with `job.run_resident(x)`."""
        return rebind_var[_Retained[Self, *Xs].Stored](_resident(self, *inputs))

    def run_into[O: TensorLike, *Xs: TensorLike](self, mut output: O, *inputs: *Xs) raises where (
        conforms_to(Self.R._Consumer[_Targets[Self.N, *Xs]], _Writer)
    ):
        """Write a reduction or row fold into a disjoint vector and complete."""
        _ = _into(self, output, *inputs)

    def run_into[A: TensorLike, B: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B], *inputs: *Xs,
    ) raises where (
        conforms_to(Self.R._Consumer[_Targets[Self.N, *Xs]], _Writer)
        or conforms_to(Self.R._Consumer[_Targets[Self.N, *Xs]], _PrefixWriter)
    ):
        """Use `job.run_into(columns, x)` for a pair of results or scalar totals and prefixes."""
        comptime if conforms_to(Self.R._Consumer[_Targets[Self.N, *Xs]], _PrefixWriter):
            _prefix_into(self, output, *inputs)
        else:
            _ = _into(self, output, *inputs)

    def run_into[A: TensorLike, B: TensorLike, C: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B, C], *inputs: *Xs,
    ) raises where (
        conforms_to(Self.R._Consumer[_Targets[Self.N, *Xs]], _Writer)
    ):
        """Use `job.run_into(columns, x)` with disjoint vectors. Write one result per row. A reduction requires one slot in each column."""
        _ = _into(self, output, *inputs)

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Self.R._Consumer[
        _Targets[Self.N, *Xs]
    ].Out where (
        not conforms_to(Self.R, _Seeded)
    ):
        """Complete an ordered reduction, row fold or prefix over vector inputs.

        A reduction returns a host scalar. A row fold returns one vector
        per scalar result and requires `-O3` on Metal. For a prefix,
        unpack the tensors with `var (totals, values) = job.run(x)`.
        """
        return rebind_var[Self.R._Consumer[_Targets[Self.N, *Xs]].Out](_natural(self, *inputs))

    def run_into[A: TensorLike, B: TensorLike, S: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B], seeds: S, *inputs: *Xs,
    ) raises where conforms_to(Self.R, _Seeded):
        """Use `job.run_into(outputs, seeds, x)` to fill disjoint final-state and emission vectors."""
        comptime R = downcast[Self.R, _Seeded]
        _scan_into[False, R](self._producer(), _RowShape(rebind[R](self.request)._rows()), output, seeds, *inputs)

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
        comptime R = downcast[Self.R, _Seeded]
        return rebind_var[_Outputs[R]](_scan[False, R](self._producer(), _RowShape(rebind[R](self.request)._rows()), seeds, _Allocate(), *inputs))

    def run[A: TensorLike, B: TensorLike, *Xs: TensorLike](
        self, seeds: Tuple[A, B], *inputs: *Xs,
    ) raises -> _Outputs[downcast[Self.R, _Seeded]] where (
        conforms_to(Self.R, _Seeded)
    ):
        """Seed each pair or Optional from columns with `job.run(seeds, x)`."""
        comptime R = downcast[Self.R, _Seeded]
        return rebind_var[_Outputs[R]](_scan[False, R](self._producer(), _RowShape(rebind[R](self.request)._rows()), seeds, _Allocate(), *inputs))

    def run[A: TensorLike, B: TensorLike, C: TensorLike, *Xs: TensorLike](
        self, seeds: Tuple[A, B, C], *inputs: *Xs,
    ) raises -> _Outputs[downcast[Self.R, _Seeded]] where (
        conforms_to(Self.R, _Seeded)
    ):
        """Pass Result seeds as `job.run((ok, values, errors), x)`."""
        comptime R = downcast[Self.R, _Seeded]
        return rebind_var[_Outputs[R]](_scan[False, R](self._producer(), _RowShape(rebind[R](self.request)._rows()), seeds, _Allocate(), *inputs))


# An explicit result parameter keeps Mojo 1.3's variadic witness
# independent of pack expansion. Only the derived type can be returned.
trait _TensorTerminal(_Terminal):
    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O: ...


__extension _Whole(_TensorTerminal):
    def run_resident[*Xs: TensorLike](self, *inputs: *Xs) raises -> _FoldStorage[Self.C].Out:
        """Keep one element per result column with `job.run_resident(x)`."""
        return rebind_var[_FoldStorage[Self.C].Out](self.rows.run(*inputs))

    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Read the completed fold, as in `indexed().fold[total]().run(x)`."""
        var result = self.run_resident(*inputs)
        comptime Storage = _FoldStorage[Self.C]
        return rebind_var[O](Storage.first(rebind[Storage.Output[type_of(_vector_layout(0))]](result)))


__extension _RunLengths(_TensorTerminal):
    pass


__extension _Grouping(_TensorTerminal):
    pass


__extension _Expansion(_TensorTerminal):
    pass


__extension _Following(_TensorTerminal):
    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Bind a view of matching positions to the downstream vector job."""
        return self._follow[False, O](*inputs)

    def run_resident[*Xs: TensorLike](self, *inputs: *Xs) raises -> downcast[
        Self.J._Default[Self._Target[_Targets[_Input[0], *Xs]]], _Resident
    ].Stored where conforms_to(Self.J._Default[Self._Target[_Targets[_Input[0], *Xs]]], _Resident):
        """Keep the downstream answer on the device with `query.then(job).run_resident(x)`."""
        comptime A = Self.J._Default[Self._Target[_Targets[_Input[0], *Xs]]]
        return self._follow[True, downcast[A, _Resident].Stored](*inputs)

    def _follow[resident: Bool, Out: Movable & Deinitable, *Xs: TensorLike](self, *inputs: *Xs) raises -> Out:
        comptime Target = Self._Target[_Targets[_Input[0], *Xs]]
        var action = self.job._natural[Target]()
        comptime A = downcast[type_of(action), _Action]

        def invoke[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm action} -> Out:
            comptime if resident:
                return rebind_var[Out](rebind[downcast[A, _Resident]](action).resident[gpu, V](ctx, view))
            else:
                return rebind_var[Out](rebind[A](action).run[gpu, V](ctx, view))

        return _after_matches(self.query, self.job._producer(), invoke, *inputs)


def _after_matches[
    N: _Node, P: Unary & Copyable, F: Unary & Copyable, M: _Node,
    Out: Movable & Deinitable, K: def[gpu: Bool, V: _IndexedView & Copyable](_Context, V) raises -> Out,
    *Xs: TensorLike,
](query: _Query[N, P, F], downstream: M, invoke: K, *inputs: *Xs) raises -> Out:
    type_of(query)._check_membership()

    def consume[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm} -> Out:
        var matches = _matches[gpu](ctx, view, query.predicate)

        def follow[B: _IndexedView & Copyable](var selected: B) raises {imm} -> Out:
            def finish[W: _IndexedView & Copyable](var bound: W) raises {imm} -> Out:
                return invoke[gpu, W](ctx, bound)

            return _resume(downstream, selected^, finish, *inputs)

        return _selected(view, matches, query.projection, follow)

    return _run[False](query._producer(), consume, *inputs)


# Like host continuations, a nested terminal needs a distinct first
# argument to replace slot zero without unpacking or owning its siblings.
comptime _TensorPack[X: TensorLike, *Ys: TensorLike] = TypeList._Concat[
    TypeList.Of[Trait=TensorLike, X]().values, Ys.values,
]()


trait _TensorSequence(_Terminal):
    def run_resident[X: TensorLike, *Ys: TensorLike, O: Movable & Deinitable](self, x: X, *others: *Ys) raises -> O: ...

    def run[
        X: TensorLike, *Ys: TensorLike,
        O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *_TensorPack[X, *Ys]]],
    ](self, x: X, *others: *Ys) raises -> O: ...


# A completed selection may replace slot zero with a different dtype.
# This recursive terminal has a scalar payload contract. Applying the
# general storage tree to an abstract recursive answer makes even an
# unrelated import of the precompiled package prohibitively expensive.
# Concrete searches resolve their columns from the known item instead.
comptime _AnswerColumns[T: Movable & Deinitable] = (
    Dynamic[.int32, 1] if T == Bool else Tuple[Dynamic[.int32, 1], Dynamic[_ScalarDType[_Payload[T]], 1]]
)


comptime _Kept[J: _Terminal, *Xs: TensorLike] = _AnswerColumns[J._Answer[_Targets[_Input[0], *Xs]]]


trait _KeepAnswer(_TensorTerminal):
    def run_resident[*Xs: TensorLike, O: Movable & Deinitable](self, *inputs: *Xs) raises -> O: ...


__extension _Completed(_TensorSequence):
    def run_resident[X: TensorLike, *Ys: TensorLike, O: Movable & Deinitable = _Kept[Self, *_TensorPack[X, *Ys]]](self, x: X, *others: *Ys) raises -> O:
        """Retain the downstream answer with `query.then(indexed().last()).run_resident(x)`."""
        var values = self.query._vector_result(x, *others)
        comptime if conforms_to(Self.J, _KeepAnswer):
            return rebind_var[O](rebind[downcast[Self.J, _KeepAnswer]](self.job).run_resident[O=O](values, *others))
        else:
            return rebind_var[O](rebind[downcast[Self.J, _TensorSequence]](self.job).run_resident[O=O](values, *others))

    def run[
        X: TensorLike, *Ys: TensorLike,
        O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *_TensorPack[X, *Ys]]],
    ](self, x: X, *others: *Ys) raises -> O:
        """Complete the selection on the input context before invoking the terminal."""
        var values = self.query._vector_result(x, *others)
        comptime if conforms_to(Self.J, _TensorTerminal):
            return rebind[downcast[Self.J, _TensorTerminal]](self.job).run[O=O](values, *others)
        else:
            return rebind[downcast[Self.J, _TensorSequence]](self.job).run[O=O](values, *others)


__extension _SelectedScan:
    def _scan_matches[S: AnyType, *Xs: TensorLike](self, seeds: S, *inputs: *Xs) raises -> _Outputs[Self.R]:
        var shape = _RowShape(self.job.request._rows())

        def start[F: _ReadSeed[Self.R]](initial: F) raises {imm} -> _Outputs[Self.R]:
            def scan[gpu: Bool, V: _IndexedView & Copyable](ctx: _Context, view: V) raises {imm} -> _Outputs[Self.R]:
                return _uniform[gpu, Self.R, 1](ctx, view, shape, _Dims[1](), initial, _Allocate())

            return _after_matches(self.query, self.job._producer(), scan, *inputs)

        return _seeded[Self.R](seeds, inputs[0], shape.rows, start)

    def run[S: TensorLike, X: TensorLike, *Ys: TensorLike](
        self, seeds: S, x: X, *others: *Ys,
    ) raises -> _Outputs[Self.R]:
        """Scan the compacted vector, retaining no positions for misses."""
        return self._scan_matches(seeds, x, *others)

    def run[A: TensorLike, B: TensorLike, X: TensorLike, *Ys: TensorLike](
        self, seeds: Tuple[A, B], x: X, *others: *Ys,
    ) raises -> _Outputs[Self.R]:
        """Use `job.run((left, right), x)` for a scan with paired state on matches."""
        return self._scan_matches(seeds, x, *others)

    def run[A: TensorLike, B: TensorLike, C: TensorLike, X: TensorLike, *Ys: TensorLike](
        self, seeds: Tuple[A, B, C], x: X, *others: *Ys,
    ) raises -> _Outputs[Self.R]:
        """Pass Result seeds as `job.run((ok, values, errors), x)`."""
        return self._scan_matches(seeds, x, *others)


__extension _MaybeTotal(_KeepAnswer):
    def run_resident[*Xs: TensorLike, O: Movable & Deinitable = _Found[Self.P.Algebra.Value]](self, *inputs: *Xs) raises -> O:
        """Keep presence and total separate with `plan.reduce_optional[M]().run_resident(x)`."""
        var present = _presence[False](self.total.parent, *inputs)
        var total = Plan(self.total.parent.copy()).combine_all[Self.P]().run_resident(*inputs)
        return rebind_var[O]((present^, total^))

    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Return None on an empty vector or read one completed scalar."""
        def read() raises {imm self, imm inputs} -> Self.P.Algebra.Value:
            return rebind_var[Self.P.Algebra.Value](self.total.run(*inputs))

        return rebind_var[O](_when_present(self._length().run(*inputs) != 0, read))


__extension _Pick:
    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Optional[_Inputs[*Xs].Element[Self.N]]:
        comptime T = _Inputs[*Xs].Element[Self.N]
        comptime S = _Storage[T]

        def read() raises {imm} -> T:
            var one = rebind_var[S.Output[type_of(_vector_layout(0))]](self._one().run(*inputs))
            return rebind_var[T](S.first(one))

        return _when_present(self._present(), read)


__extension _Partition(_TensorTerminal):
    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Return the two completed, stable vectors on the input context."""
        comptime A = Self.L._Default[_Targets[_Input[0], *Xs]].Out
        comptime B = Self.R._Default[_Targets[_Input[0], *Xs]].Out
        return rebind_var[O]((rebind_var[A](_natural(self.left, *inputs)), rebind_var[B](_natural(self.right, *inputs))))


__extension _Extreme(_KeepAnswer):
    def _best[resident: Bool, *Xs: TensorLike](
        self, *inputs: *Xs,
    ) raises -> (Dynamic[.int64, 1] if resident else Int64):
        comptime P = _Winner[_ScalarDType[Self.F.Out], Self.largest]
        var keys = Plan(self.parent.copy()).map(self.key.copy())
        var best = keys^.map_with_index[P.candidate]().combine_all[P]()
        comptime if resident:
            var (indices, _) = rebind_var[_Retained[type_of(best), *Xs].Stored](best.run_resident(*inputs))
            return rebind_var[Dynamic[.int64, 1]](indices^)
        else:
            return rebind_var[Int64](rebind_var[P.Value](best.run(*inputs))[0])

    def run_resident[*Xs: TensorLike, O: Movable & Deinitable = _Found[Self.F.Arg]](self, *inputs: *Xs) raises -> O:
        """Use `plan.min_by(key).run_resident(x)` to keep the first winner on the device."""
        var pos = self._best[True](*inputs)
        return rebind_var[O](_winner(self.parent, pos, *inputs))

    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Keep the first winning key and read only its original input."""
        var job = _Pick(Plan(self.parent.copy()), self._best[False](*inputs))
        return rebind_var[O](job.run(*inputs))


__extension _Empty(_KeepAnswer):
    def run_resident[*Xs: TensorLike, O: Movable & Deinitable = Dynamic[.int32, 1]](self, *inputs: *Xs) raises -> O:
        """Keep the empty flag on the input context with `plan.is_empty().run_resident(x)`."""
        return rebind_var[O](_presence[True](self.length._producer(), *inputs))

    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        return rebind_var[O](self.length.run(*inputs) == 0)


__extension _Endpoint(_KeepAnswer):
    def run_resident[*Xs: TensorLike, O: Movable & Deinitable = _Found[_Inputs[*Xs].Element[Self.N]]](self, *inputs: *Xs) raises -> O:
        """Use `var (present, value) = plan.first().run_resident(x)` for a resident endpoint."""
        def position(n: Int) {} -> Int64:
            return Int64(n - 1 if Self.last else 0)

        return rebind_var[O](_lookup(self.parent, position, *inputs))

    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        return rebind_var[O](self._at(self._length().run(*inputs)).run(*inputs))


__extension _Match(_KeepAnswer):
    def run_resident[*Xs: TensorLike, O: Movable & Deinitable = _Found[Self.F.Out]](self, *inputs: *Xs) raises -> O:
        """Use `plan.find(predicate).run_resident(x)` to project only a winning position."""
        var pos = rebind_var[Dynamic[.int64, 1]](self._index().run_resident(*inputs))
        var pick = self._at(0)
        return rebind_var[O](_winner(pick.plan._producer(), pos, *inputs))

    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Complete the position reduction and read only the winning projection."""
        return rebind_var[O](self._at(self._index().run(*inputs)).run(*inputs))


__extension _Cut(_TensorTerminal):
    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Complete the boundary search and retain the selected vector on its context."""
        return rebind_var[O](self._part(self._end().run(*inputs)).run(*inputs))


__extension _Truth(_KeepAnswer):
    def run_resident[*Xs: TensorLike, O: Movable & Deinitable = Dynamic[.int32, 1]](self, *inputs: *Xs) raises -> O:
        """Keep the Boolean answer as an Int32 flag with `query.run_resident(x)`."""
        return rebind_var[O](_resident(self.job, *inputs))

    def run[
        *Xs: TensorLike, O: Movable & Deinitable = Self._Answer[_Targets[_Input[0], *Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Complete a Boolean reduction and read its one scalar result."""
        return rebind_var[O](rebind_var[_Logical[Self.some].Algebra.Value](self.job.run(*inputs)) != 0)


__extension _Forked:
    def run_into[A: TensorLike, B: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B], *inputs: *Xs,
    ) raises:
        """Write both branches with `indexed().fork(f, g).run_into(columns, x)`."""
        _ = _into(self, output, *inputs)

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> _DenseOutput[Self, *Xs]:
        """Return two completed tensors, each with its own scalar type.

        For example, `var (a, b) = indexed().fork(left, right).run(x)`
        reads each position once for both branches. With `fork[True]`,
        the shared producer is stored once on the input context first.
        """
        return _render(self, *inputs)


__extension _Summing:
    def run_resident[*Xs: TensorLike](self, *inputs: *Xs) raises -> _Retained[Self, *Xs].Stored:
        """Keep the integral sum in one slot with `plan.sum().run_resident(x)`."""
        return rebind_var[_Retained[Self, *Xs].Stored](_resident(self, *inputs))

    def run_into[O: TensorLike, *Xs: TensorLike](self, mut output: O, *inputs: *Xs) raises:
        """Write the exact total to a disjoint one-element tensor and complete."""
        _ = _into(self, output, *inputs)

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Scalar[_Inputs[*Xs].Result[Self.N]]:
        """Return an exact integral total with `indexed().sum().run(x)`.

        Every subset sum must fit the projected dtype. An empty vector gives zero.
        """
        return rebind_var[Scalar[_Inputs[*Xs].Result[Self.N]]](_natural(self, *inputs))


__extension _Query:
    # A completed continuation replaces one physical slot. Keep the
    # single-column contract here, separate from the general gather.
    def _vector_result[*Xs: TensorLike](self, *inputs: *Xs) raises -> Dynamic[_ScalarDType[Self.F.Out], 1]:
        Self._check_scalar()
        return rebind_var[Dynamic[_ScalarDType[Self.F.Out], 1]](self.run(*inputs))

    def run_into[O: TensorLike, *Xs: TensorLike](self, mut output: O, *inputs: *Xs) raises -> Int:
        """Write matches in order and return their count. Reserve one slot per input position."""
        return _into(self, output, *inputs)

    def run_into[A: TensorLike, B: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B], *inputs: *Xs,
    ) raises -> Int:
        """Use `job.run_into(columns, x)` with disjoint vectors. Reserve one slot per input in each column. Return the number of matches."""
        return _into(self, output, *inputs)

    def run_into[A: TensorLike, B: TensorLike, C: TensorLike, *Xs: TensorLike](
        self, mut output: Tuple[A, B, C], *inputs: *Xs,
    ) raises -> Int:
        """Use `job.run_into(columns, x)` with disjoint vectors. Reserve one slot per input in each column. Return the number of matches."""
        return _into(self, output, *inputs)

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> _Storage[Self.Item].Out:
        """Project matching positions in order into completed tensor columns.

        For `indexed().filter[positive]().map[ratio]().run(x)`, only
        positive entries reach `ratio`. Pairs, Optionals and Results use
        the same output columns as a dense map. The inputs stay resident.
        """
        comptime assert Self.Item == Self.F.Out
        return rebind_var[_Storage[Self.Item].Out](_natural(self, *inputs))


__extension _Counting:
    def run_resident[*Xs: TensorLike](self, *inputs: *Xs) raises -> _Retained[Self, *Xs].Stored:
        """Return a completed count with `plan.count().run_resident(x)`."""
        return rebind_var[_Retained[Self, *Xs].Stored](_resident(self, *inputs))

    def run[*Xs: TensorLike](self, *inputs: *Xs) raises -> Int:
        """Count matches without evaluating the final projection.

        Use `query^.count().run(x)` for a host Int. Counting a plain input
        reads only its length. On Metal a nonempty guarded count requires
        at least `-O1`, or `-O2` for 65,536 or more inputs.
        """
        return rebind_var[Int](_natural(self, *inputs))


__extension Plan:
    def run_lengths(deinit self) -> _RunLengths[Self.N]:
        """Count adjacent equal values. Return a value vector and Int64 lengths.

        Use `var (keys, sizes) = indexed().run_lengths().run(x)` on a vector.
        Repeated values separated by a different value start another run.
        """
        return _RunLengths(self^)

    def group_by[F: Unary & Copyable, C: Fold, //, make: def() thin -> C](
        deinit self, var key: F,
    ) -> _Grouping[Self.N, F, C, make]:
        """Fold values sharing a numeric key in original order.

        Use `indexed().group_by[total](stage[key]()).run(x)`. The result
        contains first-seen keys and one tensor per summary field. Signed
        zeros group together. Each NaN forms its own group. The pure
        factory makes a fresh non-raising consumer per key. Metal
        requires `-O3`. Sorting and the completed outputs stay resident.
        """
        return _Grouping[Self.N, F, C, make](self^, key^)

    def flat_map[
        A: Movable & Deinitable, Y: Movable & Deinitable,
        //, size: def(var A) thin -> Int32, emit: def(var A, var Int) thin -> Y,
    ](deinit self) -> _Expansion[Self.N, A, Y, size, emit]:
        """Expand each item into a known number of scalars or scalar pairs.

        Use `indexed().flat_map[size, emit]().run(x)`. A pure size function
        returns a nonnegative Int32. The pure emitter receives the input
        and its zero-based local index. A pair produces separate columns.
        Both vector lengths must fit Int32.
        The total is read before allocating the resident output.
        """
        return _Expansion[Self.N, A, Y, size, emit](self^._take())

    def flatten(deinit self) -> _Shape[Self.N, flat=True]:
        """Return the scalar results in row-major order as one completed vector.

        Use `indexed().map[f]().flatten().run(x)` for a dense tensor.
        Positive-stride views can require a resident gather.
        """
        return _edit[True, False, False](self^._take(), None)

    def transpose(deinit self) -> _Shape[Self.N, multi=True, matrix_only=True]:
        """Transpose a matrix, preserving original input coordinates.

        Use `indexed().transpose().run(x)` to obtain an owned matrix.
        """
        return _edit[False, True, True](self^._take(), _Change(0, Optional[List[Int]]([1, 0]), None))

    def reverse(deinit self, axis: Int) -> _Shape[Self.N]:
        """Reverse one axis with `indexed().reverse(axis=0).run(x)`.

        A prior indexed map sees its original position. Use
        `indexed().reverse(axis=1).map[f]().sum(axis=0).run(x)` to
        reduce a transformed matrix on its own context.
        """
        return _edit[False, False, False](self^._take(), _Change(axis, None, None))

    def permute(deinit self, *axes: Int) -> _Shape[Self.N, multi=True]:
        """Reorder the axes of a tensor and complete on its context.

        For a tensor with shape (2, 3, 4), `indexed().permute(2, 0, 1).run(x)`
        has shape (4, 2, 3). Name each zero-based input axis exactly once.
        A mapped index still refers to its original input position.
        """
        var order = List[Int](capacity=len(axes))
        for axis in axes:
            order.append(axis)
        return _edit[False, True, False](self^._take(), _Change(0, Optional(order^), None))

    def slice(deinit self, start: Int, stop: Int, *, axis: Int) -> _Shape[Self.N, multi=True]:
        """Select an interval of a multidimensional tensor along one axis.

        Use `indexed().slice(1, 3, axis=1).run(x)` for columns 1 and 2.
        Bounds are strict. The result keeps its rank and stays resident.
        """
        return _edit[False, True, False](self^._take(), _Change(axis, None, Optional((start, stop))))
