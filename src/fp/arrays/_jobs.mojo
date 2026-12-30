"""Describe a computation once and run it against the supplied inputs."""

from std.builtin.rebind import rebind_var
from fp.iteration._selection import _guarded, _ValidGuard
from fp.callables.protocols import Binary, Unary
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._placement import _Backend
from ._terminals import (
    scan as _scan, Count, Compact, _GuardRequest, Reduction, _CombineAll, Prefix,
    _RowRequest, _Recurrence, _Result, _Direct, Scan, Dense,
)
from ._stages import stage as _stage, _Pass, _IsIdentity
from ._expression import ArrayBinding, Expression
from ._plan import ArrayJob, _Natural, _Node, _Input, _Map, _Slice, _Zip, _Contribution, _After, _And
from ._actions import _Write
from ._execution import _Arguments, _Evaluate, Report


# Mojo 1.3 supports the variadic default on concrete jobs. Calling it
# through an abstract job loses the witness for the input pack. Generic
# clients use Execution.run, which accepts the same pack and result.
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
trait _Steps(_Runnable):
    comptime _Count[C: _Natural]: _Result

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]: ...

    def count(deinit self) -> _Counting[Self]:
        """Describe a reusable length or match count without collecting values."""
        return _Counting(self^)

    comptime _Mapped[F: Unary & Copyable]: Movable & Deinitable

    def map[F: Unary & Copyable](deinit self, var stage: F) -> Self._Mapped[F]: ...

    comptime _Filtered[P: Unary & Copyable]: Movable & Deinitable

    def filter[P: Unary & Copyable](deinit self, var predicate: P) -> Self._Filtered[P]: ...

    def filter[A: Movable & Deinitable, //, f: def(var A) thin -> Bool](
        deinit self,
    ) -> Self._Filtered[type_of(_stage[f]())]:
        """Keep positions accepted by a static predicate."""
        return self^.filter(_stage[f]())

    def filter[
        A: Movable & Deinitable, d: DType, //, f: def(var A, var Scalar[d]) thin -> Bool,
    ](deinit self, value: Scalar[d]) -> Self._Filtered[type_of(_stage[f](value))]:
        """Bind a scalar as the second argument of a static predicate."""
        return self^.filter(_stage[f](value))

    def map[A: Movable & Deinitable, R: Movable & Deinitable, //, f: def(var A) thin -> R](
        deinit self,
    ) -> Self._Mapped[type_of(_stage[f]())]:
        """Map a static function without storing a function pointer."""
        return self^.map(_stage[f]())

    def map[
        A: Movable & Deinitable, R: Movable & Deinitable, d: DType,
        //, f: def(var A, var Scalar[d]) thin -> R,
    ](deinit self, value: Scalar[d]) -> Self._Mapped[type_of(_stage[f](value))]:
        """Bind a scalar as the second argument of a static function."""
        return self^.map(_stage[f](value))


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
struct _Query[N: _Node, P: Unary & Copyable, F: Unary & Copyable](_Steps):
    var parent: Self.N
    var predicate: Self.P
    var projection: Self.F
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = C.Keep[Self.P, Self.F, Compact]
    comptime _Count[C: _Natural] = C.Keep[Self.P, Self.F, Count]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return C.keep(self.predicate, self.projection, Compact())

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]:
        return C.keep(self.predicate, self.projection, request)

    def combine_all[M: ParallelMonoid](deinit self) -> _Rows[
        _Map[Self.N, _Contribution[Self.P, Self.F, M]], _CombineAll[M],
    ]:
        """Combine matches in order, returning the identity when none match."""
        comptime assert _ValidGuard[Self.P, Self.F]
        var rule = _guarded(self.predicate^, self.projection^)
        var stage = _Contribution[Self.P, Self.F, M](rule^)
        return Plan(self.parent^).map(stage^).combine_all[M]()

    comptime _Unchanged = _IsIdentity[Self.F] and Self.F.Arg == Self.P.Arg
    comptime _Skip[G: Unary] = _IsIdentity[G] and Self.F.Out == G.Arg
    comptime _Then[G: Unary & Copyable]: Unary & Copyable = (
        G if Self._Unchanged else (Self.F if Self._Skip[G] else _After[Self.F, G])
    )

    comptime _Mapped[G: Unary & Copyable] = _Query[Self.N, Self.P, Self._Then[G]]

    comptime _Filtered[Q: Unary & Copyable] = _Query[Self.N, _And[Self.P, Self._Then[Q]], Self.F]

    @staticmethod
    def _then[G: Unary & Copyable](var first: Self.F, var next: G) -> Self._Then[G]:
        # Drop the identity before binding or encoding the job.
        comptime if Self._Unchanged:
            return rebind_var[Self._Then[G]](next^)
        elif Self._Skip[G]:
            return rebind_var[Self._Then[G]](first^)
        else:
            return rebind_var[Self._Then[G]](_After(first^, next^))

    def map[G: Unary & Copyable](deinit self, var stage: G) -> Self._Mapped[G]:
        """Append a projection that a final count can skip."""
        return _Query(self.parent^, self.predicate^, Self._then(self.projection^, stage^))

    def filter[Q: Unary & Copyable](deinit self, var predicate: Q) -> Self._Filtered[Q]:
        """Test the current projected value only after all preceding guards."""
        # Membership and output are separate native consumers. Both can
        # need the same pure stage. Copy its descriptor, never its results.
        var test = Self._then(self.projection.copy(), predicate^)
        return _Query(self.parent^, _And(self.predicate^, test^), self.projection^)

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
    comptime _Default[C: _Natural] = C.Pair[Self.L, Self.R, Self.expensive]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return C.pair[Self.expensive](self.left, self.right)


@fieldwise_init
struct Plan[N: _Node](_Steps):
    """A reusable expression without storage, sizes or an executor.

    Build from input slots. Stages must be pure, repeatable and copyable.
    Binding copies the descriptors for referenced slots and the stored stages.
    Keep borrowed storage live and stable until the last use completes.

    Parameters:
        N: The inferred sequence of operations.
    """
    var _node: Self.N
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = C.Write[Self.N]
    comptime _Count[C: _Natural] = C.Length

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

    def zip_with[
        A: Movable & Deinitable, B: Movable & Deinitable, Y: Movable & Deinitable,
        R: _Node, //, f: def(var A, var B) thin -> Y,
    ](deinit self, var other: Plan[R]) -> Plan[_Zip[Self.N, R, type_of(_stage[f]())]]:
        """Combine corresponding positions with a static binary function."""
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
        """Read the shared producer directly for two independent dense maps."""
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
            A job for a Dense request returning two separately owned lists.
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
            A guarded job for Count or Compact. Mapping it records a
            projection evaluated only for matches during compaction.
        """
        return self^.select(predicate^, _Pass[P.Arg]())

    def select[P: Unary & Copyable, F: Unary & Copyable](
        deinit self, var predicate: P, var projection: F,
    ) -> _Query[Self.N, P, F]:
        """Record a guarded projection for later binding.

        Parameters:
            P: A total Boolean test.
            F: A projection defined on matches.

        Args:
            predicate: The owned test.
            projection: The owned projection.

        Returns:
            A job whose bind method produces a native selection.
        """
        return _Query(self._node^, predicate^, projection^)


def slot[index: Int = 0]() -> Plan[_Input[index]] where index >= 0:
    """Refer to an input supplied when binding a job.

    Parameters:
        index: Zero-based input position. Omit it for the first input.

    Returns:
        A plan reading the input at that position.
    """
    return Plan(_Input[index]())


trait Execution(Movable, Deinitable):
    """Run host jobs with an optional scalar or SIMD override."""

    def _strategy(self) -> Optional[_Backend]: ...

    # Lists, spans and descriptors are sized. An unconstrained pack also
    # matches explicit terminals and can steal the reduction or scan call.
    def explain[J: ArrayJob, *Xs: Sized & Movable & Deinitable](
        self, job: J, *args: *Xs,
    ) raises -> Report:
        """Inspect the natural result without evaluating the job."""
        return _Evaluate[True](self._strategy()).natural(job, *args)

    def run[J: ArrayJob, *Xs: Sized & Movable & Deinitable](
        mut self, job: J, *args: *Xs,
    ) raises -> J._Default[_Arguments[*Xs]].Out:
        """Return the owned result described by the job."""
        return _Evaluate[False](self._strategy()).natural(job, *args)

    def run_into[N: _Node, d: DType, *Xs: Sized & Movable & Deinitable](
        mut self, job: Plan[N], mut output: List[Scalar[d]], *args: *Xs,
    ) raises:
        """Write a dense job into an existing list, leaving its suffix intact.

        Reserve one initialized slot per result. Keep output disjoint from
        every input.

        Parameters:
            N: Inferred plan structure.
            d: Native result dtype.
            Xs: Scalar lists, spans or source descriptors.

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
        _ = _Evaluate[False](self._strategy()).dispatch(job, _Write[d, True, o](output), *args)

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
            Xs: Scalar lists, spans or source descriptors.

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
        var owned = _Arguments[*Xs].keep(job.predicate, job.projection, Compact())
        comptime assert type_of(owned).Y == d
        var action = owned^.to_span(rebind[Span[Scalar[type_of(owned).Y], o]](output))
        return _Evaluate[False](self._strategy()).dispatch(job, action, *args)

    def explain[T: _Direct, //, N: _Node, *Xs: Movable & Deinitable](
        self, job: Plan[N], request: T, *args: *Xs,
    ) raises -> Report:
        """Plan a host result with one source per slot.

        Parameters:
            T: Dense or Count.
            N: The inferred plan structure.
            Xs: Borrowed scalar lists, spans or source descriptors.

        Args:
            job: A reusable computation.
            request: The requested result.
            args: Borrowed sources in slot order.

        Returns:
            The host strategy, validated length and scratch requirements.

        Raises:
            Error: The job, input domain or configuration is invalid.
        """
        return _Evaluate[True](self._strategy()).direct(job, request, *args)

    def run[T: _Direct, //, N: _Node, *Xs: Movable & Deinitable](
        mut self, job: Plan[N], request: T, *args: *Xs,
    ) raises -> _Arguments[*Xs].Direct[N, T].Out:
        """Return an owned result.

        Parameters:
            T: Dense or Count.
            N: The inferred plan structure.
            Xs: Borrowed scalar lists, spans or source descriptors.

        Args:
            job: A reusable computation.
            request: The requested result.
            args: Borrowed sources in slot order.

        Returns:
            An independent host list or the validated length.

        Raises:
            Error: Validation or execution failed.
        """
        return _Evaluate[False](self._strategy()).direct(job, request, *args)

    def explain[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Xs: Movable & Deinitable](
        self, job: _Forked[N, L, R, costly], request: Dense, *args: *Xs,
    ) raises -> Report:
        """Plan both consumers, including shared temporary storage."""
        return _Evaluate[True](self._strategy()).natural(job, *args)

    def run[N: _Node, L: Unary & Copyable, R: Unary & Copyable, costly: Bool, *Xs: Movable & Deinitable](
        mut self, job: _Forked[N, L, R, costly], request: Dense, *args: *Xs,
    ) raises -> _Arguments[*Xs].Pair[L, R, costly].Out:
        """Return two separately owned dense outputs in branch order."""
        return _Evaluate[False](self._strategy()).natural(job, *args)

    def explain[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest, *Xs: Movable & Deinitable](
        self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> Report:
        """Plan or evaluate a guarded count or stable projection."""
        return _Evaluate[True](self._strategy()).dispatch(job, _Arguments[*Xs].keep(job.predicate, job.projection, request), *args)

    def run[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest, *Xs: Movable & Deinitable](
        mut self, job: _Query[N, P, F], request: T, *args: *Xs,
    ) raises -> _Arguments[*Xs].Keep[P, F, T].Out:
        """Plan or evaluate a guarded count or stable projection."""
        return _Evaluate[False](self._strategy()).dispatch(job, _Arguments[*Xs].keep(job.predicate, job.projection, request), *args)

    def explain[
        N: _Node, P: ParallelMonoid, *Xs: Movable & Deinitable,
    ](
        self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> Report:
        """Plan a reduction over independent input slots."""
        return _Evaluate[True](self._strategy()).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def run[
        N: _Node, P: ParallelMonoid, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Reduction[P], *args: *Xs,
    ) raises -> type_of(request._resolve[_Arguments[*Xs]]()).Out:
        """Evaluate a reduction over independent input slots."""
        return _Evaluate[False](self._strategy()).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def explain[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: Movable & Deinitable,
    ](
        self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> Report:
        """Plan a prefix over independent input slots."""
        return _Evaluate[True](self._strategy()).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def run[
        N: _Node, P: ParallelMonoid, reverse: Bool, exclusive: Bool, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Prefix[P, reverse, exclusive], *args: *Xs,
    ) raises -> type_of(request._resolve[_Arguments[*Xs]]()).Out:
        """Evaluate a prefix over independent input slots."""
        return _Evaluate[False](self._strategy()).dispatch(job, request._resolve[_Arguments[*Xs]](), *args)

    def explain[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: Movable & Deinitable,
    ](
        self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> Report:
        """Plan a scan over independent input slots."""
        return self.explain(job, request, Span(seeds), *args)

    def run[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: List[C], *args: *Xs,
    ) raises -> type_of(_Arguments[*Xs].bind(request, Span(seeds))).Out:
        """Evaluate a scan over independent input slots."""
        return self.run(job, request, Span(seeds), *args)

    def explain[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin, *Xs: Movable & Deinitable,
    ](
        self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: Span[C, o], *args: *Xs,
    ) raises -> Report:
        """Plan a scan over independent input slots."""
        return _Evaluate[True](self._strategy()).dispatch(job, _Arguments[*Xs].bind(request, seeds), *args)

    def run[
        N: _Node, C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin, *Xs: Movable & Deinitable,
    ](
        mut self, job: Plan[N], request: Scan[C, X, Y, step, reverse], seeds: Span[C, o], *args: *Xs,
    ) raises -> type_of(_Arguments[*Xs].bind(request, seeds)).Out:
        """Evaluate a scan over independent input slots."""
        return _Evaluate[False](self._strategy()).dispatch(job, _Arguments[*Xs].bind(request, seeds), *args)


struct Executor(Execution):
    """Inspect or override scalar and SIMD execution on the host."""
    var force: Optional[_Backend]

    def __init__(out self, *, var force: Optional[_Backend] = None):
        self.force = force^

    def _strategy(self) -> Optional[_Backend]:
        return self.force.copy()
