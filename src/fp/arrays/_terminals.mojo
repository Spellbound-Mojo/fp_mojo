"""Result descriptions shared by synchronous and queued array consumers."""

from std.builtin.rebind import downcast, rebind_var
from fp.iteration._views import _Pointwise, _UnaryMap
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from fp.algebra.protocols import Monoid, _start_as, _combine_as
from fp.algebra._accumulation import _Combine
from fp.algebra.monoids import BoolAnyMonoid, BoolAllMonoid, ProductMonoid
from fp.iteration._properties import _NativeScalar
from fp.algebra.instances import _OptionalElement
from fp.data._result import _ResultType
from fp.iteration._selection_views import _known_count
from ._stages import stage as _stage, _After
from fp._internal.errors import _propagate_error
from fp.iteration.adapters import map, filter_map
from fp.iteration.consumers import Fold, fold, _ResultForm, _FormOf, _Transformed, _PairedFold, _StatesOf
from fp.iteration.reductions import _Monoidal
from fp.iteration._sources import _IndexedView


# Reverse traversal changes which side receives the new item. All
# targets still combine adjacent values in original input order.
struct _OrderedTerms[P: ParallelMonoid, T: Movable & Deinitable, reverse: Bool = False]:
    comptime K = _Combine[Self.P.Algebra]

    @staticmethod
    def empty() -> Self.T:
        comptime assert Self.K.Error == Never and Self.K.Acc == Self.T
        return rebind_var[Self.T](_start_as[Never, Self.K]())

    @staticmethod
    def join(var acc: Self.T, var item: Self.T) -> Self.T:
        comptime assert Self.K.Error == Never and Self.K.Acc == Self.T
        var a = rebind_var[Self.K.Acc](acc^)
        var x = rebind_var[Self.K.Acc](item^)
        comptime if Self.reverse:
            return rebind_var[Self.T](_combine_as[Never, Self.K](x^, a^))
        else:
            return rebind_var[Self.T](_combine_as[Never, Self.K](a^, x^))


# Evidence belongs to the final map, and only to its own algebra. Another
# map, or reducing the same values under another monoid, loses the proof.
trait _GuardTerms(Unary):
    def _known[P: ParallelMonoid, V: _IndexedView](
        self, source: V, rows: Int,
    ) -> Optional[P.Algebra.Value]: ...


def _flag(var keep: Bool) -> Int32:
    return Int32(Int(keep))


comptime _Indicator[P: Unary & Copyable] = _After[P, type_of(_stage[_flag]())]


def _indicator[P: Unary & Copyable](var predicate: P) -> _Indicator[P]:
    comptime assert P.Error == Never and P.Out == Bool, "expected a total Boolean predicate"
    return _After(predicate^, _stage[_flag]())


# Logical positions are nonnegative. The sentinel exceeds every valid
# index and take/drop already clip it to the length of the bound view.
struct _LeastPosition(Monoid, ParallelMonoid):
    comptime Algebra = Self
    comptime Value = Int64

    @staticmethod
    def empty() -> Int64:
        return Int64.max

    @staticmethod
    def combine(var left: Int64, var right: Int64) -> Int64:
        return min(left, right)


def _candidate[hit: Bool](var i: Int, var matches: Bool) -> Int64:
    return Int64(i) if matches == hit else _LeastPosition.empty()


# Native Bool differs from a scalar tensor element. Reuse the count
# representation for storage and the Boolean algebra for combination.
struct _Flags[some: Bool](Monoid):
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        comptime if Self.some:
            return _flag(BoolAnyMonoid.empty())
        else:
            return _flag(BoolAllMonoid.empty())

    @staticmethod
    def combine(var left: Int32, var right: Int32) -> Int32:
        comptime if Self.some:
            return _flag(BoolAnyMonoid.combine(left != 0, right != 0))
        else:
            return _flag(BoolAllMonoid.combine(left != 0, right != 0))


struct _Logical[some: Bool](ParallelMonoid):
    comptime Algebra = _Flags[Self.some]


__extension _After(_GuardTerms):
    def _known[M: ParallelMonoid, V: _IndexedView](self, source: V, rows: Int) -> Optional[M.Algebra.Value]:
        # A whole-view count cannot establish a result for each separate row.
        comptime if Self == _Indicator[Self.F] and (M == _Logical[True] or M == _Logical[False]):
            if rows == 1:
                var count = _known_count(source, self.first)
                if count:
                    var yes = count.value() > 0 if M == _Logical[True] else count.value() == len(source)
                    return Optional(rebind_var[M.Algebra.Value](_flag(yes)))
        return None


trait _KnownTerms:
    def _total[P: ParallelMonoid](self, rows: Int) -> Optional[P.Algebra.Value]: ...


__extension _Pointwise(_KnownTerms):
    def _total[P: ParallelMonoid](self, rows: Int) -> Optional[P.Algebra.Value]:
        comptime if conforms_to(Self.S, _GuardTerms):
            comptime F = downcast[Self.S, _GuardTerms]
            comptime assert Self == _UnaryMap[Self.V, F]
            return rebind[F](self.operands)._known[P](self.source, rows)
        else:
            return None


def _known_total[V: _IndexedView, //, P: ParallelMonoid](view: V, rows: Int = 1) -> Optional[P.Algebra.Value]:
    comptime if conforms_to(V, _KnownTerms):
        return rebind[downcast[V, _KnownTerms]](view)._total[P](rows)
    else:
        return None


def _require_slots(n: Int, capacity: Int) raises:
    if capacity < n:
        raise Error("array terminal output is too short")


trait _Result(Movable, Deinitable):
    comptime Out: Movable & Deinitable


# The plan owns only the native request. Its execution supplies the
# corresponding typed consumer without a dependency on host or MAX code.
trait _SeedTargets:
    comptime Bound[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ]: _Result

    @staticmethod
    def bind[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ](request: Scan[C, X, Y, step, reverse], seeds: Span[C, o]) -> Self.Bound[
        C, X, Y, step, reverse, o
    ]: ...


trait _RowSink(_Result):
    def __init__(out self, rows: Int): ...


trait _RowTargets:
    comptime Folded[C: Fold, make: def() thin -> C, parallel: AnyType]: _RowSink
    comptime Total[P: ParallelMonoid]: _Result
    comptime Prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool]: _Result

    @staticmethod
    def total[P: ParallelMonoid](request: Reduction[P], allow_empty: Bool) -> Self.Total[P]: ...

    @staticmethod
    def prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool](
        request: Prefix[P, reverse, exclusive],
    ) -> Self.Prefixes[P, reverse, exclusive]: ...


trait _RowRequest(Copyable, Deinitable):
    comptime _Consumer[T: _RowTargets]: _Result

    def _resolve[T: _RowTargets](self) -> Self._Consumer[T]: ...


comptime _Payload[T: Movable & Deinitable]: Movable & Deinitable = (
    downcast[T, _ResultType].Value if conforms_to(T, _ResultType) else _OptionalElement[T]
)
comptime _Conditional[T: Movable & Deinitable] = _NativeScalar[_Payload[T]] and (
    _NativeScalar[downcast[T, _ResultType].Error] if conforms_to(T, _ResultType)
    else T == Optional[_Payload[T]]
)


struct _RowResults[conditional: Bool](_ResultForm):
    comptime Leaf[T: Movable & Deinitable] = T if _NativeScalar[T] or (Self.conditional and _Conditional[T]) else Never
    comptime Pair[A: AnyType, B: AnyType] = Tuple[
        downcast[A, Movable & Deinitable], downcast[B, Movable & Deinitable]
    ]


# Match each underlying consumer, even if two branches have the same
# accumulator type. Only the actual product algebra proves both laws.
trait _ProductSummary:
    @staticmethod
    def _check_children[C: _PairedFold](): ...


__extension ProductMonoid(_ProductSummary):
    @staticmethod
    def _check_children[C: _PairedFold]():
        _require_summary[C.First, Self.L]()
        _require_summary[C.Second, Self.R]()


def _require_summary[C: Fold, M: Monoid]():
    comptime if conforms_to(C, _Transformed):
        _require_summary[downcast[C, _Transformed].Base, M]()
    elif conforms_to(C, _PairedFold):
        comptime assert conforms_to(M, _ProductSummary), "paired folds require a matching ProductMonoid"
        downcast[M, _ProductSummary]._check_children[downcast[C, _PairedFold]]()
    else:
        comptime assert C == _Monoidal[M], "parallel row folds need the matching monoid consumer"


@fieldwise_init
struct _FoldRows[C: Fold, make: def() thin -> C, parallel: AnyType = NoneType](_RowRequest):
    var rows: Int
    comptime _Consumer[T: _RowTargets] = T.Folded[Self.C, Self.make, Self.parallel]

    @staticmethod
    def _check():
        comptime assert Self.C.Error == Never, "row folds require a non-raising consumer"
        comptime assert Self.C.Out == _FormOf[Self.C, _RowResults[True]], "row folds require native scalar leaves"
        comptime if Self.parallel != NoneType:
            comptime assert conforms_to(Self.parallel, ParallelMonoid), "expected a ParallelMonoid witness"
            comptime P = downcast[Self.parallel, ParallelMonoid]
            _check_parallel[P]()
            _require_summary[Self.C, P.Algebra]()
            comptime assert Self.C.Acc == _StatesOf[Self.C, _RowResults[False]], "parallel row folds require scalar state leaves"

    def _resolve[T: _RowTargets](self) -> Self._Consumer[T]:
        return Self._Consumer[T](self.rows)

    @staticmethod
    @inline(.always)
    def _at[V: _IndexedView](view: V, row: Int, width: Int) -> Self.C.Out:
        return Self._range(view, row * width, width)

    @staticmethod
    @inline(.always)
    def _range[V: _IndexedView](view: V, start: Int, width: Int) -> Self.C.Out:
        # The ordinary consumer controls every pull, including the first.
        # No row or consumer state is shared with another invocation.
        try:
            var positions = range(start, start + width)
            comptime if Self.C.Input == V.Element:
                def read(var i: Int) {imm view} -> V.Element:
                    return view._read(i)

                return fold(map(positions, read), Self.make())
            else:
                # Skip misses inside this row. Keep an optional intact
                # when the consumer itself accepts that exact type.
                comptime assert V.Element == Optional[Self.C.Input], "row fold input must match the producer"
                # The closure signature must expose Optional for Mojo
                # to infer the filter_map payload through V.Element.
                def select(var index: Int) {imm view} -> Optional[Self.C.Input]:
                    return rebind_var[Optional[Self.C.Input]](view._read(index))

                return fold(filter_map(positions, select), Self.make())
        except e:
            comptime assert type_of(e) == Never
            _propagate_error[Never](e^)


trait _GuardRequest(Copyable, Deinitable):
    """Keep a list argument distinct from an explicit guarded request."""
    pass


@fieldwise_init
struct Count(_GuardRequest):
    """Request just the number of matches, without evaluating any projection."""
    pass


@fieldwise_init
struct Compact(_GuardRequest):
    """Request the stable prefix of guarded projections and its length."""
    pass


@fieldwise_init
struct Dense(Copyable, Deinitable):
    """Request one output per input position in the original order."""
    pass


@fieldwise_init
struct Reduction[P: ParallelMonoid](_RowRequest):
    """Request one nonempty ordered reduction.

    Parameters:
        P: Permission for adjacent regrouping of the supplied monoid.
    """
    comptime _Consumer[T: _RowTargets] = T.Total[Self.P]

    def _resolve[T: _RowTargets](self) -> Self._Consumer[T]:
        return T.total(self, False)


@fieldwise_init
struct _CombineAll[P: ParallelMonoid](_RowRequest):
    comptime _Consumer[T: _RowTargets] = T.Total[Self.P]

    def _resolve[T: _RowTargets](self) -> Self._Consumer[T]:
        return T.total(Reduction[Self.P](), True)


@fieldwise_init
struct Prefix[P: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](_RowRequest):
    """Request a prefix at each position and a total per equal-length row.

    Empty rows produce the identity. Suffixes preserve operand order.
    Use Prefix[P, reverse=True, exclusive=True](rows) for the total
    strictly after each position.

    Parameters:
        P: Permission for adjacent regrouping of the supplied monoid.
        reverse: Traverse from the end of each row.
        exclusive: Emit before incorporating the current element.
    """
    var rows: Int
    comptime _Consumer[T: _RowTargets] = T.Prefixes[Self.P, Self.reverse, Self.exclusive]

    def _resolve[T: _RowTargets](self) -> Self._Consumer[T]:
        return T.prefixes(self)


@fieldwise_init
struct Scan[
    C: Movable & Deinitable, X: Movable & Deinitable, Y: Movable & Deinitable,
    step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool = False,
](Copyable):
    """Request a sequential carry and emission per item in each row.

    Supply one seed per row at execution. Empty rows keep their seed.
    Emitted values retain their original positions in either direction.

    Parameters:
        C: Carry type.
        X: Input type.
        Y: Emitted type.
        step: Pure non-raising transition consuming the carry and input.
        reverse: Traverse from the end of each row.
    """
    var rows: Int


def scan[
    C: Movable & Deinitable, X: Movable & Deinitable, Y: Movable & Deinitable,
    //, step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool = False,
](rows: Int) -> Scan[C, X, Y, step, reverse]:
    """Infer the carry, input and output types of a row scan from its step.

    Parameters:
        C: Inferred carry type.
        X: Inferred input type.
        Y: Inferred emitted type.
        step: Static non-raising transition returning the next carry and emission.
        reverse: Visit the last position of each row first.

    Args:
        rows: Number of equal-length rows to validate at execution.

    Returns:
        A Scan request. Supply one seed per row when running it.
    """
    return Scan[C, X, Y, step, reverse](rows)


trait _Seeded(_Result):
    comptime Carry: Copyable & Deinitable
    comptime Input: Copyable & Deinitable
    comptime Emission: Copyable & Deinitable
    comptime Reverse: Bool

    @staticmethod
    def _advance(var carry: Self.Carry, var item: Self.Input) -> Tuple[Self.Carry, Self.Emission]: ...

    def _rows(self) -> Int: ...

    comptime Bound[T: _SeedTargets, o: ImmOrigin]: _Result

    def bind[T: _SeedTargets, o: ImmOrigin](self, seeds: Span[Self.Carry, o]) -> Self.Bound[T, o]: ...


# Only managed scans require copyable values. Keep the original transition
# and its exact request type, and supply the seed origin at invocation.
@fieldwise_init
struct _Recurrence[
    C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
    step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool,
](_RowRequest, _Seeded):
    var request: Scan[Self.C, Self.X, Self.Y, Self.step, Self.reverse]
    comptime Carry = Self.C
    comptime Input = Self.X
    comptime Emission = Self.Y
    comptime Reverse = Self.reverse
    comptime Out = Tuple[List[Self.C], List[Self.Y]]
    comptime Bound[T: _SeedTargets, o: ImmOrigin] = T.Bound[Self.C, Self.X, Self.Y, Self.step, Self.reverse, o]
    comptime _Consumer[T: _RowTargets] = _Recurrence[Self.C, Self.X, Self.Y, Self.step, Self.reverse]

    @staticmethod
    def _advance(var carry: Self.C, var item: Self.X) -> Tuple[Self.C, Self.Y]:
        return Self.step(carry^, item^)

    def _rows(self) -> Int:
        return self.request.rows

    def _resolve[T: _RowTargets](self) -> Self:
        return self.copy()

    def bind[T: _SeedTargets, o: ImmOrigin](self, seeds: Span[Self.C, o]) -> Self.Bound[T, o]:
        return T.bind(self.request, seeds)


def _width(n: Int, rows: Int) raises -> Int:
    if rows < 1 or n % rows:
        raise Error("expected a positive number of equal-length rows")
    return n // rows


@inline(.always)
def _position[reverse: Bool](i: Int, n: Int) -> Int:
    return n - 1 - i if reverse else i
