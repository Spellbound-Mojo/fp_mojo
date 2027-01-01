"""Describe a computation once and run it against the supplied inputs."""

from std.builtin.rebind import downcast, rebind_var
from fp.iteration._properties import _NativeScalar
from fp.iteration.consumers import Fold
from fp._internal.native_collections import _TrivialArrayElement
from fp.iteration._sources import _SpanView, _IndexedView
from fp.iteration._properties import _FactInteger
from fp.iteration._lanes import _HasTest
from fp.iteration._selection_plan import _Membership
from .indexed import Indexed, _borrow
from fp.iteration._selection import _guarded, _Guarded, _ValidGuard
from fp.callables.protocols import Binary, Unary
from fp.algebra._parallel import ParallelMonoid
from fp.algebra.instances import _OptionalElement
from fp.algebra.monoids import _ExactSum, BoolAllMonoid, BoolAnyMonoid
from fp.algebra.protocols import Monoid
from fp.iteration._placement import _Backend
from ._terminals import (
    scan as _scan, Count, Compact, Reduction, _CombineAll, Prefix,
    _RowRequest, _Recurrence, _Result, Scan, _FoldRows,
)
from ._stages import stage as _stage, _After, _Fluent, _Pass, _GuardChain, _present, _payload, _OptionalRead
from ._expression import ArrayBinding, Expression
from ._plan import ArrayJob, _Natural, _PairTargets, _Node, _Input, _Map, _Slice, _Zip, _Contribution
from ._actions import _Write
from ._execution import _Arguments, _Evaluate, Report


# Mojo 1.3 supports the variadic default on concrete jobs. Calling it
# through an abstract job loses the witness for the input pack. Generic
# clients use Executor.run, which accepts the same pack and result.
trait _Runnable(ArrayJob):
    def run[*Xs: Sized & Movable & Deinitable](
        self, *inputs: *Xs,
    ) raises -> Self._Default[_Arguments[*Xs]].Out:
        """Evaluate on borrowed host lists or spans and return the owned result.

        For a scan, supply the initial states before the input slots.
        """
        var executor = Executor()
        return executor.run(self, *inputs)


# A runtime function argument cannot supply a thin compile-time
# parameter. Keep that adaptation common to plain and guarded plans.
trait _Steps(_Runnable, _Fluent):
    comptime _Written: Movable & Deinitable

    def run_into[d: DType, *Xs: Sized & Movable & Deinitable](
        self, mut output: List[Scalar[d]], *inputs: *Xs,
    ) raises -> Self._Written:
        """Write to disjoint initialized storage. Guarded jobs return the count."""
        return self.run_into(Span(output), *inputs)

    def run_into[d: DType, o: MutOrigin, *Xs: Sized & Movable & Deinitable](
        self, output: Span[Scalar[d], o], *inputs: *Xs,
    ) raises -> Self._Written: ...

    comptime _Count[C: _Natural]: _Result

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]: ...

    def count(deinit self) -> _Counting[Self]:
        """Describe a reusable length or match count without collecting values."""
        return _Counting(self^)


@fieldwise_init
struct _Rows[N: _Node, R: _RowRequest](_Runnable):
    var parent: Self.N
    var request: Self.R
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = Self.R._Consumer[C]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return self.request._resolve[C]()


def _flag(var keep: Bool) -> Int32:
    return Int32(Int(keep))


comptime _Indicator[P: Unary & Copyable] = _After[P, type_of(_stage[_flag]())]


def _indicator[P: Unary & Copyable](var predicate: P) -> _Indicator[P]:
    comptime assert P.Error == Never and P.Out == Bool, "expected a total Boolean predicate"
    return _After(predicate^, _stage[_flag]())


# Only test the predicate. Its projection cannot affect membership and
# need not be encoded, copied or evaluated to prove a count.
comptime _CanProve[V: _IndexedView, P: Unary] = (
    _FactInteger[V.Element] and _NativeScalar[V.Element] and _HasTest[P]
)


def _known_count[V: _IndexedView, P: Unary & Copyable](view: V, predicate: P) -> Optional[Int]:
    if not len(view):
        return Optional(0)
    comptime if _CanProve[V, P]:
        comptime assert _ValidGuard[P, _Pass[P.Arg]]
        var rule = _guarded(predicate.copy(), _Pass[P.Arg]())
        return _Membership.for_view(view, rule).count()
    else:
        return None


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


@fieldwise_init
struct _Truth[N: _Node, some: Bool]:
    var job: _Rows[_Map[Self.N, type_of(_stage[_flag]())], _CombineAll[_Logical[Self.some]]]

    def run[*Xs: Sized & Movable & Deinitable](self, *inputs: *Xs) raises -> Bool:
        """Evaluate the independent predicates and return a Boolean."""
        return self.job.run(*inputs) != 0


@fieldwise_init
struct _Summing[N: _Node](_Runnable):
    # A plain input slot acquires its dtype only when the caller binds it.
    var parent: Self.N
    comptime _Parent = Self.N
    comptime _Request[C: _Natural] = _CombineAll[_ExactSum[C.Result[Self.N]]]
    comptime _Default[C: _Natural] = Self._Request[C]._Consumer[C]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        _ExactSum[C.Result[Self.N]].check()
        return Self._Request[C]()._resolve[C]()


@fieldwise_init
struct _Counting[J: _Steps](_Runnable):
    var job: Self.J
    comptime _Parent = Self.J._Parent
    comptime _Default[C: _Natural] = Self.J._Count[C]

    def _producer(ref self) -> ref[self] Self._Parent:
        return self.job._producer()

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return self.job._count[C](Count())


@fieldwise_init
struct _Query[N: _Node, P: Unary & Copyable, F: Unary & Copyable](_Steps, _GuardChain):
    var parent: Self.N
    var predicate: Self.P
    var projection: Self.F
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = C.Keep[Self.P, Self.F, Compact]
    comptime _Count[C: _Natural] = C.Keep[Self.P, _Pass[Self.P.Arg], Count]

    comptime _Written = Int

    def run_into[d: DType, o: MutOrigin, *Xs: Sized & Movable & Deinitable](
        self, output: Span[Scalar[d], o], *inputs: *Xs,
    ) raises -> Self._Written:
        """Write matches in order and return the length of the initialized prefix."""
        var executor = Executor()
        return executor.run_into(self, output, *inputs)

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        comptime assert _ValidGuard[Self.P, Self.F], "selection requires matching non-raising stages"
        return C.keep(self.predicate, self.projection, Compact())

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]:
        # A later filter already owns the projections it needs. Validate
        # the original job, then drop the final projection before placement.
        Self._check_membership()
        return C.keep(self.predicate, _Pass[Self.P.Arg](), request)

    @staticmethod
    def _check_membership():
        comptime assert _ValidGuard[Self.P, Self.F], "selection requires matching non-raising stages"
        comptime assert _NativeScalar[Self.F.Out], "selection requires a scalar projection"

    # Membership can end before the final projection. The projection
    # retains the complete optional computation for single-position reads.
    comptime _Read = _OptionalRead[Self.F].Source if _OptionalRead[Self.F].Present else _Guarded[Self.P, Self.F]
    comptime _Items = _Map[Self.N, Self._Read]

    @staticmethod
    def _read(var predicate: Self.P, var projection: Self.F) -> Self._Read:
        comptime assert _ValidGuard[Self.P, Self.F]
        comptime if _OptionalRead[Self.F].Present:
            return rebind_var[Self._Read](_OptionalRead[Self.F].read(projection))
        else:
            return rebind_var[Self._Read](_guarded(predicate^, projection^))

    def _items(deinit self) -> Plan[Self._Items]:
        return Plan(self.parent^).map(Self._read(self.predicate^, self.projection^))

    def fold_rows[C: Fold, //, make_consumer: def() thin -> C](
        deinit self, rows: Int,
    ) -> _Rows[Self._Items, _FoldRows[C, make_consumer]]:
        """Fold the matches in each original row, stopping independently.

        Use `indexed().filter(positive).fold_rows[first_two](2)` to give
        each half its own consumer. Empty rows still call start and finish.
        """
        return self^._items().fold_rows[make_consumer](rows)

    comptime _Sum = _ExactSum[_Guarded[Self.P, Self.F].Output]

    def sum(deinit self) -> _Rows[
        Self._Terms[Self._Sum], _CombineAll[Self._Sum],
    ]:
        """Sum integral matches in their projected type. Every subset sum must fit."""
        Self._Sum.check()
        return self^.combine_all[Self._Sum]()

    def combine_all[M: ParallelMonoid](deinit self) -> _Rows[
        Self._Terms[M], _CombineAll[M],
    ]:
        """Combine matches in order, returning the identity when none match."""
        return self^._contributions[M]().combine_all[M]()

    def prefix[M: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](
        deinit self, rows: Int,
    ) -> _Rows[Self._Terms[M], Prefix[M, reverse, exclusive]]:
        """Compute one prefix per original position, using the identity for misses.

        Use `indexed().filter(positive).prefix[Add](2)` to keep two rows
        of running totals. Reverse and exclusive prefixes keep their positions.
        """
        return self^._contributions[M]().prefix[M, reverse, exclusive](rows)

    comptime _Terms[M: ParallelMonoid] = _Map[Self.N, _Contribution[Self._Read, M]]

    def _contributions[M: ParallelMonoid](deinit self) -> Plan[Self._Terms[M]]:
        var read = Self._read(self.predicate^, self.projection^)
        return Plan(self.parent^).map(_Contribution[Self._Read, M](read^))

    comptime _Test = Self.P
    comptime _Project = Self.F
    comptime _Base = Self.N
    comptime _With[Q: Unary & Copyable, G: Unary & Copyable] = _Query[Self.N, Q, G]

    def _parts(deinit self) -> Tuple[Self.N, Self.P, Self.F]:
        return (self.parent^, self.predicate^, self.projection^)

    @staticmethod
    def _build[Q: Unary & Copyable, G: Unary & Copyable](
        var parent: Self.N, var predicate: Q, var projection: G,
    ) -> Self._With[Q, G]:
        return _Query(parent^, predicate^, projection^)

    def bind[*Bs: ArrayBinding & Copyable](
        self, *args: *Bs,
    ) raises -> Self.N.Bound[*Bs].Selected[Self.P, Self.F]:
        """Bind a guarded job to native inputs in slot order.

        Parameters:
            Bs: Independently readable, copyable descriptors.

        Args:
            args: Indexed spans or tensor bindings.

        Returns:
            The native selection retaining the original storage origins.

        Raises:
            Error: A slice is invalid for the supplied inputs.
        """
        return self.parent._bind[*Bs](args).select(self.predicate.copy(), self.projection.copy())


@fieldwise_init
struct _Forked[N: _Node, L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](_Runnable):
    var parent: Self.N
    var left: Self.L
    var right: Self.R
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = downcast[C, _PairTargets].Pair[Self.L, Self.R, Self.expensive]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return downcast[C, _PairTargets].pair[Self.expensive](self.left, self.right)


comptime _OptionalQuery[N: _Node, F: Unary & Copyable, T: Movable & Deinitable] = _Query[
    N, _After[F, type_of(_stage[_present[T]]())], _After[F, type_of(_stage[_payload[T]]())],
]


@fieldwise_init
struct _Singleton[N: _Node]:
    var node: Self.N

    def _take(deinit self) -> Self.N:
        return self.node^


@fieldwise_init
struct Plan[N: _Node](_Steps):
    """A reusable expression without storage, sizes or an executor.

    Build from input slots. Stages must be pure, repeatable and copyable.
    Binding copies the descriptors for referenced slots and the stored stages.
    Keep borrowed storage live and stable until the last use completes.

    Examples:
        ```mojo
        var job = indexed().filter(Above(Int32(0))).map(add(Int32(5)))
        var xs: List[Int32] = [-1, 3, 0, 7]
        var values = job.run(xs)
        print(len(xs), len(values))
        ```

    See also:
        `docs/examples/array_job.mojo`

    Parameters:
        N: The inferred sequence of operations.
    """
    var _node: Self.N
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = C.Write[Self.N]
    comptime _Count[C: _Natural] = C.Length

    comptime _Written = NoneType

    def run_into[d: DType, o: MutOrigin, *Xs: Sized & Movable & Deinitable](
        self, output: Span[Scalar[d], o], *inputs: *Xs,
    ) raises -> Self._Written:
        """Write the dense result and leave any unused suffix unchanged.

        A mutable list is also accepted. The destination must be disjoint
        from every input and already contain space for the entire result.

        Parameters:
            d: The exact result dtype.
            o: The destination span's mutable origin.
            Xs: The independent host input types.

        Args:
            output: Initialized storage for the result.
            inputs: Lists or spans in input order.

        Returns:
            None after the synchronous write completes.

        Raises:
            Error: Invalid bounds or insufficient output capacity.
        """
        var executor = Executor()
        return executor.run_into(self, output, *inputs)

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]:
        return C.Length()

    def _producer(ref self) -> ref[self] Self.N:
        return self._node

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return C.Write[Self.N]()

    def _take(deinit self) -> Self.N:
        return self._node^

    def bind[*Bs: ArrayBinding & Copyable](self, *args: *Bs) raises -> Expression[Self.N.Bound[*Bs]]:
        """Bind this job to native inputs in slot order.

        Parameters:
            Bs: Independently readable, copyable descriptors.

        Args:
            args: Indexed spans or tensor bindings.

        Returns:
            A lazy expression retaining the supplied storage origins.

        Raises:
            Error: A slice is invalid for the supplied inputs.
        """
        return self._node._bind[*Bs](args)

    def any[A: Movable & Deinitable, //, p: def(var A) thin -> Bool](
        deinit self,
    ) -> _Truth[_Map[Self.N, type_of(_stage[p]())], True]:
        """Return whether a pure, total predicate accepts at least one item.

        Every position may be read. An empty input gives False.

        Parameters:
            A: The element type.
            p: A non-raising predicate valid at every position.

        Returns:
            A reusable Boolean reduction.

        Examples:
            ```mojo
            var found = indexed().any[above_zero]().run(xs)
            assert_equal(found, True)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.map[p]()._truth[True]()

    def all[A: Movable & Deinitable, //, p: def(var A) thin -> Bool](
        deinit self,
    ) -> _Truth[_Map[Self.N, type_of(_stage[p]())], False]:
        """Return whether a pure, total predicate accepts every item.

        Every position may be read. An empty input gives True.

        Parameters:
            A: The element type.
            p: A non-raising predicate valid at every position.

        Returns:
            A reusable Boolean reduction.

        Examples:
            ```mojo
            var valid = indexed().all[above_zero]().run(xs)
            assert_equal(valid, False)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.map[p]()._truth[False]()

    def _truth[some: Bool](deinit self) -> _Truth[Self.N, some]:
        return _Truth[Self.N, some](self^.map[_flag]().combine_all[_Logical[some]]())

    def sum(deinit self) -> _Summing[Self.N]:
        """Sum integral results using the existing parallel addition algebra.

        Every subset sum must fit the projected type. Use an ordered iterator
        for floating-point summation.

        Returns:
            A reusable job returning zero on empty input in the projected type.
        """
        return _Summing(self._node^)

    def combine_all[P: ParallelMonoid](deinit self) -> _Rows[Self.N, _CombineAll[P]]:
        """Combine values in order, returning the monoid identity on empty input.

        Parameters:
            P: Explicit permission to regroup adjacent segments.

        Returns:
            A job producing one value of the algebra.
        """
        return _Rows(self._node^, _CombineAll[P]())

    def reduce[P: ParallelMonoid](deinit self) -> _Rows[Self.N, Reduction[P]]:
        """Describe an ordered reduction over a nonempty input.

        Parameters:
            P: Explicit permission to regroup adjacent segments.

        Returns:
            A job producing one value of the algebra.
        """
        return _Rows(self._node^, Reduction[P]())

    def prefix[P: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](
        deinit self, rows: Int,
    ) -> _Rows[Self.N, Prefix[P, reverse, exclusive]]:
        """Describe an ordered prefix and total for each row.

        Parameters:
            P: Explicit permission to regroup adjacent segments.
            reverse: Traverse each row from the end.
            exclusive: Exclude the element at the current position.

        Args:
            rows: Positive number of equal-length rows.

        Returns:
            A job producing row totals and prefixes in input positions.
        """
        return _Rows(self._node^, Prefix[P, reverse, exclusive](rows))

    def fold_rows[C: Fold, //, make_consumer: def() thin -> C](
        deinit self, rows: Int,
    ) -> _Rows[Self.N, _FoldRows[C, make_consumer]]:
        """Fold each equal-length row in order with a fresh consumer.

        A row stops pulling positions when its consumer finishes. Empty
        rows still start and finish their consumer. Use a pure, non-raising
        factory with a scalar consumer or a product of them. On a GPU all
        local values must also be device-compatible.

        Examples:
            ```mojo
            var rows = indexed().fold_rows[total](2)
            var totals = rows.run(xs)
            assert_equal(totals, [Int32(2), 7])
            ```

        See also:
            `docs/examples/array_job.mojo`

        Parameters:
            C: The consumer type inferred from the factory.
            make_consumer: A compile-time function creating one consumer per row.

        Args:
            rows: A positive row count dividing the number of positions.

        Returns:
            One result per row. Paired consumers keep their native tuples on the host.
        """
        _FoldRows[C, make_consumer]._check()
        return _Rows(self._node^, _FoldRows[C, make_consumer](rows))

    def scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        //, step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool = False,
    ](deinit self, rows: Int) -> _Rows[Self.N, _Recurrence[C, X, Y, step, reverse]]:
        """Describe an ordered scan with one seed per row supplied at execution.

        Parameters:
            C: Inferred carry type.
            X: Inferred input type.
            Y: Inferred emission type.
            step: Static non-raising transition returning a carry and emission.
            reverse: Traverse each row from the end.

        Args:
            rows: Positive number of equal-length rows.

        Returns:
            A job producing final carries and emissions in input positions.
        """
        return _Rows(self._node^, _Recurrence(_scan[step, reverse](rows)))

    def take(deinit self, n: Int) -> Plan[_Slice[Self.N]]:
        """Keep at most n positions. A nonpositive count keeps none.

        Args:
            n: Number of positions, clipped to the current length at binding.

        Returns:
            A plan over up to the first n positions.
        """
        return Plan(_Slice(self._node^, 0, max(n, 0), 1, True))

    def drop(deinit self, n: Int) -> Plan[_Slice[Self.N]]:
        """Skip up to n positions. A nonpositive count skips none.

        Args:
            n: Number of positions, clipped to the current length at binding.

        Returns:
            A plan over the remaining positions.
        """
        return Plan(_Slice(self._node^, max(n, 0), Int.max, 1, True))

    def slice(deinit self, start: Int, stop: Int, step: Int = 1) -> Plan[_Slice[Self.N]]:
        """Record a half-open restriction checked at binding time.

        Args:
            start: First position.
            stop: Exclusive upper bound.
            step: Positive stride.

        Returns:
            A restricted plan.
        """
        return Plan(_Slice(self._node^, start, stop, step, False))

    comptime _Mapped[F: Unary & Copyable] = Plan[_Map[Self.N, F]]

    def map[F: Unary & Copyable](deinit self, var stage: F) -> Plan[_Map[Self.N, F]]:
        """Record an independent transformation.

        Parameters:
            F: A non-raising unary operation.

        Args:
            stage: The owned operation.

        Returns:
            A plan with the stage appended.
        """
        return Plan(_Map(self._node^, stage^))

    def filter_map[
        A: Movable & Deinitable, B: Movable & Deinitable, //, f: def(var A) thin -> Optional[B],
    ](deinit self) -> _OptionalQuery[Self.N, type_of(_stage[f]()), B]:
        """Keep the present results of a pure optional projection in input order.

        As with other indexed operations, the function must be repeatable.
        Output can evaluate a matching position again. A count only needs
        to check presence. No optional value is stored in a tensor.

        Parameters:
            A: The producer's scalar type.
            B: The retained scalar type.
            f: A pure function returning an optional value.

        Returns:
            A guarded plan supporting further maps, filters and reductions.

        Examples:
            ```mojo
            var kept = indexed().filter_map[positive]()
            assert_equal(kept.run(xs), [Int32(3), 7])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.filter_map(_stage[f]())

    def filter_map[F: Unary & Copyable](
        deinit self, var stage: F,
    ) -> _OptionalQuery[Self.N, F, _OptionalElement[F.Out]] where (
        F.Out == Optional[_OptionalElement[F.Out]] and F.Error == Never
    ):
        """Select the present results of a repeatable optional stage.

        Parameters:
            F: A copyable non-raising unary operation returning an Optional.

        Args:
            stage: A pure projection that may run again on accepted positions.

        Returns:
            A guarded plan that preserves the native payload type.
        """
        comptime B = _OptionalElement[F.Out]
        var test = _After(stage.copy(), _stage[_present[B]]())
        var project = _After(stage^, _stage[_payload[B]]())
        return rebind_var[_OptionalQuery[Self.N, F, B]](_Query(self^._take(), test^, project^))

    def broadcast(deinit self) -> _Singleton[Self.N]:
        """Use one right-hand value at every position of a vector zip.

        The right plan must yield exactly one value, even when the left
        vector is empty. Each read borrows that position on the input
        device. An ordinary zip still stops at the shorter vector.

        Returns:
            A right operand for `zip_with` that validates its size at binding.

        Examples:
            ```mojo
            var offsets = indexed().zip_with[shift](indexed[1]().broadcast())
            var base: List[Int32] = [2]
            var changed = offsets.run(xs, base)
            assert_equal(changed, [Int32(1), 5, 2, 9])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Singleton(self^._take())

    def zip_with[
        A: Movable & Deinitable, B: Movable & Deinitable, Y: Movable & Deinitable,
        R: _Node, //, f: def(var A, var B) thin -> Y,
    ](deinit self, var other: _Singleton[R]) -> Plan[_Zip[Self.N, R, type_of(_stage[f]()), True]]:
        """Combine each position with one explicitly broadcast value.

        Parameters:
            A: Element type on the left.
            B: Element type on the right.
            Y: Result of the operation.
            R: The right input plan.
            f: Pure binary function taking the left value first.

        Args:
            other: The result of calling `broadcast()` on a one-element plan.

        Returns:
            A plan with the left operand's length.
        """
        return self^.zip_with(other^, _stage[f]())

    def zip_with[R: _Node, F: Binary & Copyable](
        deinit self, var other: _Singleton[R], var stage: F,
    ) -> Plan[_Zip[Self.N, R, F, True]]:
        """Apply a binary stage to each position and a singleton operand.

        Parameters:
            R: The right computation.
            F: A pure binary operation.

        Args:
            other: A one-element plan marked with `broadcast()`.
            stage: The owned operation.

        Returns:
            A plan retaining the stage and both inputs.
        """
        return Plan(_Zip[Self.N, R, F, True](self^._take(), other^._take(), stage^))

    def zip_with[
        A: Movable & Deinitable, B: Movable & Deinitable, Y: Movable & Deinitable,
        R: _Node, //, f: def(var A, var B) thin -> Y,
    ](deinit self, var other: Plan[R]) -> Plan[_Zip[Self.N, R, type_of(_stage[f]())]]:
        """Combine corresponding positions with a static binary function.

        Parameters:
            A: Element type on the left.
            B: Element type on the right.
            Y: Type produced for each pair.
            R: The right input plan.
            f: A plain function that takes the left element first.

        Args:
            other: The right operand, consumed into the expression.

        Returns:
            A lazy expression that applies `f` at each matching index.
        """
        return self^.zip_with(other^, _stage[f]())

    def zip_with[R: _Node, F: Binary & Copyable](
        deinit self, var other: Plan[R], var stage: F,
    ) -> Plan[_Zip[Self.N, R, F]]:
        """Combine two subplans through the shorter input.

        Parameters:
            R: The right computation.
            F: A non-raising binary operation.

        Args:
            other: A plan using the same input slots.
            stage: The owned operation.

        Returns:
            A plan retaining both operands.
        """
        return Plan(_Zip(self._node^, other^._take(), stage^))

    # Mojo requires defaulted parameters after L and R. Delegate so the
    # existing fork[expensive, L, R] parameter order remains available.
    def fork[L: Unary & Copyable, R: Unary & Copyable](
        deinit self, var left: L, var right: R,
    ) -> _Forked[Self.N, L, R, False]:
        """Read the shared producer directly for two independent dense maps.

        Parameters:
            L: First mapping operation.
            R: Second mapping operation.

        Args:
            left: Transform for the first output.
            right: Transform for the second output.

        Returns:
            A reusable job that computes both outputs from the same input.
        """
        return self^.fork[False](left^, right^)

    def fork[expensive: Bool, L: Unary & Copyable, R: Unary & Copyable](
        deinit self, var left: L, var right: R,
    ) -> _Forked[Self.N, L, R, expensive]:
        """Request two independent dense maps of the same scalar producer.

        Parameters:
            expensive: Store the shared producer once when true.
            L: First projection type.
            R: Second projection type.

        Args:
            left: Total stage for the first output.
            right: Total stage for the second output.

        Returns:
            A job returning two separately owned lists.
        """
        return _Forked[Self.N, L, R, expensive](self._node^, left^, right^)

    comptime _Filtered[P: Unary & Copyable] = _Query[Self.N, P, _Pass[P.Arg]]

    def filter[P: Unary & Copyable](deinit self, var predicate: P) -> _Query[Self.N, P, _Pass[P.Arg]]:
        """Keep matching values in input order, optionally mapping them later.

        Parameters:
            P: A total Boolean test.

        Args:
            predicate: The owned test.

        Returns:
            A guarded job that returns matching values in order. Mapping it records a
            projection evaluated only for matches during compaction.
        """
        return _Query(self._node^, predicate^, _Pass[P.Arg]())


def indexed[T: Copyable & Deinitable, o: ImmOrigin](
    items: Span[T, o],
) -> Indexed[_SpanView[T, o]] where _TrivialArrayElement[T]:
    """Borrow stable contiguous storage for independent reads.

    Parameters:
        T: An element with trivial copy and destruction.
        o: The native span origin retained by the expression.

    Args:
        items: A span whose elements stay unchanged throughout evaluation.

    Returns:
        A lazy expression over all positions, including an empty domain.
    """
    return _borrow(items)


def indexed[T: Copyable & Deinitable](
    items: List[T],
) -> Indexed[_SpanView[T, origin_of(items[0])]] where _TrivialArrayElement[T]:
    """Borrow an entire list for independent reads.

    Parameters:
        T: An element with trivial copy and destruction.

    Args:
        items: A list kept stable through the last read.

    Returns:
        The same borrowed view as an explicit span, including for an empty list.
    """
    return indexed(Span(items))


def indexed[index: Int = 0]() -> Plan[_Input[index]] where index >= 0:
    """Build a reusable job and pass its inputs to `run`.

    Use `indexed()` for the first input and `indexed[1]()` for the next.
    If you already have a list or span, `indexed(items)` borrows it instead.
    Keep that storage alive and unchanged through the last read.

    Examples:
        ```mojo
        var xs: List[Int32] = [2, 3, 4]

        # Borrow an input for a reusable job. All partial sums here fit Int32.
        var total = indexed().map[square]().sum()
        assert_equal(total.run(xs), 29)
        ```

    See also:
        `docs/examples/everyday.mojo`

    Parameters:
        index: Zero-based input position. Omit it for the first input.

    Returns:
        A plan reading the input at that position.
    """
    return Plan(_Input[index]())


struct Executor(Movable, Deinitable):
    """Inspect or override scalar and SIMD execution on the host."""
    var force: Optional[_Backend]

    def __init__(out self, *, var force: Optional[_Backend] = None):
        self.force = force^

    # Lists and spans are sized. An unconstrained pack also
    # matches explicit terminals and can steal the reduction or scan call.
    def explain[J: ArrayJob, *Xs: Sized & Movable & Deinitable](
        self, job: J, *args: *Xs,
    ) raises -> Report:
        """Inspect the natural result without evaluating the job.

        Parameters:
            J: The reusable job type.
            Xs: The borrowed input types.

        Args:
            job: The computation to bind.
            args: Lists or spans in input order.

        Returns:
            The validated host execution report.

        Raises:
            Error: The input domain or request is invalid.
        """
        return _Evaluate[True](self.force.copy()).natural(job, *args)

    def run[J: ArrayJob, *Xs: Sized & Movable & Deinitable](
        mut self, job: J, *args: *Xs,
    ) raises -> J._Default[_Arguments[*Xs]].Out:
        """Return the owned result described by the job.

        Parameters:
            J: The reusable job type.
            Xs: The borrowed input types.

        Args:
            job: The computation to bind.
            args: Lists or spans in input order.

        Returns:
            The owned result in the type specified by the job.

        Raises:
            Error: Validation or execution failed.
        """
        return _Evaluate[False](self.force.copy()).natural(job, *args)

    def run_into[N: _Node, d: DType, *Xs: Sized & Movable & Deinitable](
        mut self, job: Plan[N], mut output: List[Scalar[d]], *args: *Xs,
    ) raises:
        """Write a dense job into an existing list, leaving its suffix intact.

        Reserve one initialized slot per result. Keep output disjoint from
        every input.

        Parameters:
            N: Inferred plan structure.
            d: Native result dtype.
            Xs: Scalar lists or spans.

        Args:
            job: The dense computation.
            output: Existing mutable storage with one slot per result.
            args: Borrowed inputs in slot order.

        Raises:
            Error: Invalid bounds, insufficient space, or an unavailable CPU strategy.
        """
        self.run_into(job, Span(output), *args)

    def run_into[N: _Node, d: DType, o: MutOrigin, *Xs: Sized & Movable & Deinitable](
        mut self, job: Plan[N], output: Span[Scalar[d], o], *args: *Xs,
    ) raises:
        """Write into a disjoint mutable span using the synchronous executor."""
        _ = _Evaluate[False](self.force.copy()).dispatch(job, _Write[d, True, o](output), *args)

    def run_into[N: _Node, P: Unary & Copyable, F: Unary & Copyable, d: DType, *Xs: Sized & Movable & Deinitable](
        mut self, job: _Query[N, P, F], mut output: List[Scalar[d]], *args: *Xs,
    ) raises -> Int:
        """Write matches in order and return the number written.

        Provide disjoint initialized space for every candidate. The suffix
        after the last match stays unchanged, even when no positions match.

        Parameters:
            N: Inferred plan structure.
            P: Membership predicate.
            F: Projection applied to matches.
            d: Native result dtype.
            Xs: Scalar lists or spans.

        Args:
            job: The guarded computation.
            output: Disjoint initialized storage for every candidate.
            args: Borrowed inputs in slot order.

        Returns:
            The number of positions written.

        Raises:
            Error: Invalid bounds, insufficient space, or an unavailable CPU strategy.
        """
        return self.run_into(job, Span(output), *args)

    def run_into[
        N: _Node, P: Unary & Copyable, F: Unary & Copyable, d: DType, o: MutOrigin,
        *Xs: Sized & Movable & Deinitable,
    ](
        mut self, job: _Query[N, P, F], output: Span[Scalar[d], o], *args: *Xs,
    ) raises -> Int:
        """Write matches into disjoint initialized space for every candidate."""
        comptime assert F.Out == Scalar[d], "destination must match the projection"
        var owned = job._natural[_Arguments[*Xs]]()
        comptime assert type_of(owned).Y == d
        var action = owned^.to_span(rebind[Span[Scalar[type_of(owned).Y], o]](output))
        return _Evaluate[False](self.force.copy()).dispatch(job, action, *args)

    def explain[J: _Steps, *Xs: Sized & Movable & Deinitable](
        self, job: J, request: Count, *args: *Xs,
    ) raises -> Report:
        """Inspect a count without consuming the reusable job.

        Parameters:
            J: The reusable job type.
            Xs: The borrowed input types.

        Args:
            job: The computation to bind.
            request: Count positions or matches.
            args: Lists or spans in input order.

        Returns:
            The host report for counting without the final projection.

        Raises:
            Error: The input domain or request is invalid.
        """
        return _Evaluate[True](self.force.copy()).dispatch(job, job._count[_Arguments[*Xs]](request), *args)

    def run[J: _Steps, *Xs: Sized & Movable & Deinitable](
        mut self, job: J, request: Count, *args: *Xs,
    ) raises -> J._Count[_Arguments[*Xs]].Out:
        """Count positions or matches without running the final projection.

        Parameters:
            J: The reusable job type.
            Xs: The borrowed input types.

        Args:
            job: The computation to bind.
            request: Count positions or matches.
            args: Lists or spans in input order.

        Returns:
            The number of positions or matches.

        Raises:
            Error: Validation or execution failed.
        """
        return _Evaluate[False](self.force.copy()).dispatch(job, job._count[_Arguments[*Xs]](request), *args)

    def explain[N: _Node, R: _RowRequest, *Xs: Sized & Movable & Deinitable](
        self, job: Plan[N], request: R, *args: *Xs,
    ) raises -> Report:
        """Inspect a row request without consuming the plan or evaluating stages."""
        return _Evaluate[True](self.force.copy()).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def run[N: _Node, R: _RowRequest, *Xs: Sized & Movable & Deinitable](
        mut self, job: Plan[N], request: R, *args: *Xs,
    ) raises -> R._Consumer[_Arguments[*Xs]].Out:
        """Apply a reduction, prefix or scan while keeping the input plan reusable."""
        return _Evaluate[False](self.force.copy()).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    # Native Scan admits move-only values. Managed scans require copyable
    # inputs, carries and emissions. Keep the stronger constraint
    # here and let the same recurrence bind lists and spans at dispatch.
    def explain[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool,
        S: Sized & Movable & Deinitable, *Xs: Sized & Movable & Deinitable,
    ](
        self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: S, *args: *Xs,
    ) raises -> Report:
        """Inspect a scan with the seed list or span before the inputs."""
        return self.explain(job, _Recurrence(request.copy()), seeds, *args)

    def run[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool,
        S: Sized & Movable & Deinitable, *Xs: Sized & Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: S, *args: *Xs,
    ) raises -> _Recurrence[C, X, Y, step, reverse].Out:
        """Run a scan with the seed list or span before the inputs."""
        return self.run(job, _Recurrence(request.copy()), seeds, *args)
