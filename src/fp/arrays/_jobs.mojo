"""Describe a computation once and run it against the supplied inputs."""

from std.builtin.rebind import downcast, rebind_var
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.iteration.consumers import Fold
from fp._internal.native_collections import _TrivialArrayElement
from fp.iteration._sources import _SpanView
from .indexed import Indexed, _borrow
from fp.iteration._selection import _guarded, _Guarded, _ValidGuard
from fp.callables.protocols import Binary, Unary
from fp.algebra._parallel import ParallelMonoid
from fp.algebra.instances import _OptionalElement
from fp.algebra.monoids import _ExactSum
from fp.iteration._placement import _Backend
from ._terminals import (
    scan as _scan, Count, Compact, Reduction, _CombineAll, Prefix,
    _RowRequest, _Seeded, _Recurrence, _Result, Scan, _FoldRows, _Indicator, _indicator, _Logical, _LeastPosition, _candidate,
)
from ._stages import stage as _stage, _After, _Fluent, _Pass, _GuardChain, _present, _payload, _OptionalRead, _OnPresent
from ._expression import ArrayBinding, Expression
from ._plan import ArrayJob, _Natural, _PairTargets, _Node, _Input, _Map, _Slice, _Zip, _Join, _Contribution, _WithIndex
from fp.data._result import Result as _Outcome
from fp.functions.tupled import Tupled, tupled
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


trait _NeedsSeeds:
    pass


@fieldwise_init
struct _Rows[N: _Node, R: _RowRequest](_Runnable, _NeedsSeeds where conforms_to(R, _Seeded)):
    var parent: Self.N
    var request: Self.R
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = Self.R._Consumer[C]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return self.request._resolve[C]()


# A terminal that rebinds its input (for example, to read a winner)
# needs an owner through its last read. A natural ArrayJob can instead
# consume a borrowed indexed view directly.
trait _Terminal(Movable, Deinitable):
    comptime _Answer[C: _Natural]: Movable & Deinitable


# An explicit result parameter keeps Mojo 1.3's variadic witness
# independent of pack expansion. Only the derived type can be returned.
trait _HostTerminal(_Terminal):
    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O: ...


@fieldwise_init
struct _Truth[N: _Node, P: Unary & Copyable, some: Bool](_HostTerminal):
    comptime _Answer[C: _Natural] = Bool
    var job: _Rows[_Map[Self.N, _Indicator[Self.P]], _CombineAll[_Logical[Self.some]]]

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Evaluate the independent predicates and return a Boolean."""
        return rebind_var[O](self.job.run(*inputs) != 0)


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


def _as_optional[T: Movable & Deinitable](var x: T) -> Optional[T]:
    return Optional(x^)


# Retain the last stage's native result even when Mojo defers which
# equivalent projection survives identity and filter_map simplification.
@fieldwise_init
struct _Query[N: _Node, P: Unary & Copyable, F: Unary & Copyable, Item: Movable & Deinitable = F.Out](_Steps, _GuardChain):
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
        return executor.run_into(rebind[_Query[Self.N, Self.P, Self.F]](self), output, *inputs)

    def _resolved(deinit self) -> _Query[Self.N, Self.P, Self.F]:
        comptime assert Self.Item == Self.F.Out
        return _Query(self.parent^, self.predicate^, self.projection^)

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        Self._check_membership()
        return C.keep(self.predicate, self.projection, Compact())

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]:
        # A later filter already owns the projections it needs. Validate
        # the original job, then drop the final projection before placement.
        Self._check_membership()
        return C.keep(self.predicate, _Pass[Self.P.Arg](), request)

    @staticmethod
    def _check_membership():
        comptime assert _ValidGuard[Self.P, Self.F], "selection requires matching non-raising stages"

    @staticmethod
    def _check_scalar():
        Self._check_membership()
        comptime assert _NativeScalar[Self.F.Out], "selection requires a scalar projection"

    # Membership can end before the final projection. The projection
    # retains the complete optional computation for single-position reads.
    # Only native scalar inputs and outputs have a SIMD lane rule.
    # Other items use the same optional filter and map as filter_map.
    comptime _Lanes = _NativeScalar[Self.P.Arg] and _NativeScalar[Self.F.Out]
    comptime _Read = (
        _OptionalRead[Self.F].Source if _OptionalRead[Self.F].Present else
        _Guarded[Self.P, Self.F] if Self._Lanes else
        _After[_After[type_of(_stage[_as_optional[Self.P.Arg]]()), _OnPresent[Self.P, True]], _OnPresent[Self.F, False]]
    )
    comptime _Items = _Map[Self.N, Self._Read]

    @staticmethod
    def _read(var predicate: Self.P, var projection: Self.F) -> Self._Read:
        comptime assert _ValidGuard[Self.P, Self.F]
        comptime if _OptionalRead[Self.F].Present:
            return rebind_var[Self._Read](_OptionalRead[Self.F].read(projection))
        elif Self._Lanes:
            return rebind_var[Self._Read](_guarded(predicate^, projection^))
        else:
            var accept = _After(_stage[_as_optional[Self.P.Arg]](), _OnPresent[Self.P, True](predicate^))
            return rebind_var[Self._Read](_After(accept^, _OnPresent[Self.F, False](projection^)))

    def then[J: ArrayJob](deinit self, var job: J) -> _Following[Self.N, Self.P, Self.F, J] where (
        not conforms_to(J, _NeedsSeeds)
    ):
        """Use the selected sequence as slot zero of another indexed job.

        For example, `indexed().filter[p]().then(indexed().drop(1).take(2))`
        keeps the second and third matches. Numbering starts on the new
        sequence. Other slots keep their input indices. Host inputs use a
        temporary list. Tensors normally store just the matching positions.
        """
        return _Following(self^._resolved(), job^)

    def then[J: _Terminal](deinit self, var job: J) -> _Completed[Self.N, Self.P, Self.F, J]:
        """Run a terminal such as `indexed().last()` on the compacted matches.

        The completed list or tensor stays alive through the last read.
        Later input slots keep their original numbers.
        """
        return _Completed(self^._resolved(), job^)

    def then[M: _Node, R: _RowRequest & _Seeded](
        deinit self, var job: _Rows[M, R],
    ) -> _SelectedScan[Self.N, Self.P, Self.F, M, R]:
        """Scan only matches with `query.then(indexed().scan[step](1)).run(seeds, x)`."""
        return _SelectedScan(self^._resolved(), job^)

    comptime _Found[Q: Unary & Copyable] = _Match[Self.N, Self._Filtered[Q]._Test, Self._Filtered[Q]._Project]

    def find[A: Movable & Deinitable, //, f: def(var A) thin -> Bool](
        deinit self,
    ) -> Self._Found[type_of(_stage[f]())]:
        """Find the first projected match satisfying a pure static predicate."""
        return self^.find(_stage[f]())

    def find[Q: Unary & Copyable](deinit self, var predicate: Q) -> Self._Found[Q]:
        """Search the projected matches without compacting them first."""
        return _Match(self^.filter(predicate^)._resolved())

    def _items(deinit self) -> Plan[Self._Items]:
        return Plan(self.parent^).map(Self._read(self.predicate^, self.projection^))

    def scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        //, step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool = False,
    ](deinit self, rows: Int) -> _Rows[Self._Items, _Recurrence[C, X, Y, step, reverse]]:
        """Scan the original positions, passing an absent Optional for each miss.

        For `indexed().filter(positive).scan[step](rows).run(seeds, x)`,
        the step chooses both the next carry and the emission on a miss.
        A rejected position never reaches the final projection.
        """
        return self^._items().scan[step, reverse](rows)

    def fold[C: Fold, //, make_consumer: def() thin -> C](deinit self) -> _Whole[Self._Items, C, make_consumer]:
        """Fold the projected matches in order, stopping on demand.

        Use `indexed().filter[above_zero]().fold[total]().run(xs)` to
        skip misses without allocating a list of accepted values.
        """
        return self^._items().fold[make_consumer]()

    def fold_rows[C: Fold, //, make_consumer: def() thin -> C, parallel: AnyType = NoneType](
        deinit self, rows: Int,
    ) -> _Rows[Self._Items, _FoldRows[C, make_consumer, parallel]]:
        """Fold the matches in each original row, stopping independently.

        Use `indexed().filter(positive).fold_rows[first_two](2)` to give
        each half its own consumer. Empty rows still call start and finish.
        """
        return self^._items().fold_rows[make_consumer, parallel](rows)

    comptime _Sum = _ExactSum[_Guarded[Self.P, Self.F].Output]

    def sum(deinit self) -> _Rows[
        Self._Terms[Self._Sum], _CombineAll[Self._Sum],
    ] where Self._Sum.dtype.is_integral():
        """Sum integral matches in their projected type. Every subset sum must fit."""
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
    comptime _Projected = Self.Item
    comptime _Base = Self.N
    comptime _With[Q: Unary & Copyable, G: Unary & Copyable, Y: Movable & Deinitable] = _Query[Self.N, Q, G, Y]

    def _parts(deinit self) -> Tuple[Self.N, Self.P, Self.F]:
        return (self.parent^, self.predicate^, self.projection^)

    @staticmethod
    def _build[Q: Unary & Copyable, G: Unary & Copyable](
        var parent: Self.N, var predicate: Q, var projection: G,
    ) -> Self._With[Q, G, G.Out]:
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


# A continuation has to replace slot zero before it can forward the
# pack. Mojo cannot split a borrowed variadic pack after entering run.
comptime _HostPack[X: Sized & Movable & Deinitable, *Ys: Sized & Movable & Deinitable] = TypeList._Concat[
    TypeList.Of[Trait=Sized & Movable & Deinitable, X]().values, Ys.values,
]()


trait _HostSequence(_Terminal):
    def run[
        X: Sized & Movable & Deinitable, *Ys: Sized & Movable & Deinitable,
        O: Movable & Deinitable = Self._Answer[_Arguments[*_HostPack[X, *Ys]]],
    ](self, x: X, *others: *Ys) raises -> O: ...


@fieldwise_init
struct _Following[N: _Node, P: Unary & Copyable, F: Unary & Copyable, J: ArrayJob](_HostSequence):
    var query: _Query[Self.N, Self.P, Self.F]
    var job: Self.J
    comptime _Target[C: _Natural] = C.Matches[Self.J._Parent, _Map[Self.N, Self.F]]
    comptime _Answer[C: _Natural] = Self.J._Default[Self._Target[C]].Out

    def run[
        X: Sized & Movable & Deinitable, *Ys: Sized & Movable & Deinitable,
        O: Movable & Deinitable = Self._Answer[_Arguments[*_HostPack[X, *Ys]]],
    ](self, x: X, *others: *Ys) raises -> O:
        """Run the next job on the ordered matches and remaining slots."""
        var values = self.query.run(x, *others)
        var executor = Executor()
        return rebind_var[O](executor.run(self.job, values, *others))


@fieldwise_init
struct _Completed[N: _Node, P: Unary & Copyable, F: Unary & Copyable, J: _Terminal](
    _Terminal, _HostSequence where conforms_to(J, _HostTerminal) or conforms_to(J, _HostSequence)
):
    var query: _Query[Self.N, Self.P, Self.F]
    var job: Self.J
    comptime _Answer[C: _Natural] = Self.J._Answer[C.Matches[_Input[0], _Map[Self.N, Self.F]]]

    def run[
        X: Sized & Movable & Deinitable, *Ys: Sized & Movable & Deinitable,
        O: Movable & Deinitable = Self._Answer[_Arguments[*_HostPack[X, *Ys]]],
    ](self, x: X, *others: *Ys) raises -> O where (conforms_to(Self.J, _HostTerminal) or conforms_to(Self.J, _HostSequence)):
        """Run the terminal on a temporary list of matches."""
        var values = self.query.run(x, *others)
        comptime if conforms_to(Self.J, _HostTerminal):
            return rebind[downcast[Self.J, _HostTerminal]](self.job).run[O=O](values, *others)
        else:
            return rebind[downcast[Self.J, _HostSequence]](self.job).run[O=O](values, *others)


# The seed pack precedes the data slots. It never supplies slot zero.
@fieldwise_init
struct _SelectedScan[N: _Node, P: Unary & Copyable, F: Unary & Copyable, M: _Node, R: _RowRequest & _Seeded]:
    var query: _Query[Self.N, Self.P, Self.F]
    var job: _Rows[Self.M, Self.R]

    def run[S: Sized & Movable & Deinitable, X: Sized & Movable & Deinitable, *Xs: Sized & Movable & Deinitable](
        self, seeds: S, x: X, *inputs: *Xs,
    ) raises -> Self.R.Out:
        """Scan the compacted matches with the supplied row seeds."""
        var values = self.query.run(x, *inputs)
        return rebind_var[Self.R.Out](self.job.run(seeds, values, *inputs))


comptime _Positions[N: _Node, P: Unary & Copyable, hit: Bool] = _Rows[
    _WithIndex[_Map[N, P], type_of(_stage[_candidate[hit]]())], _CombineAll[_LeastPosition]
]


def _positions[N: _Node, P: Unary & Copyable, //, hit: Bool](
    parent: N, predicate: P,
) -> _Positions[N, P, hit]:
    comptime assert P.Error == Never and P.Out == Bool, "expected a total Boolean predicate"
    return Plan(parent.copy()).map(predicate.copy()).map_with_index[_candidate[hit]]().combine_all[_LeastPosition]()


# Host and tensor clients resolve run against different input packs.
# Delay reading the result until the logical extent or position is known.
def _when_present[T: Movable & Deinitable, K: def() raises -> T, //](
    present: Bool, var read: K,
) raises -> Optional[T]:
    if not present:
        return None
    return Optional(read())


@fieldwise_init
struct _MaybeTotal[N: _Node, P: ParallelMonoid](_HostTerminal):
    comptime _Answer[C: _Natural] = Optional[Self.P.Algebra.Value]
    var total: _Rows[Self.N, Reduction[Self.P]]

    def _length(self) -> _Counting[Plan[Self.N]]:
        return Plan(self.total.parent.copy()).count()

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Validate the bound vector and reduce it when nonempty."""
        def read() raises {imm self, imm inputs} -> Self.P.Algebra.Value:
            return rebind_var[Self.P.Algebra.Value](self.total.run(*inputs))

        return rebind_var[O](_when_present(self._length().run(*inputs) != 0, read))


# A position is either a validated index in this plan or the missing
# sentinel. Rebinding a one-element slice delays even a partial projection
# until its membership has been established.
@fieldwise_init
struct _Pick[N: _Node]:
    var plan: Plan[Self.N]
    var position: Int64

    def _one(self) -> Plan[_Slice[_Slice[Self.N]]]:
        return Plan(self.plan._node.copy()).drop(Int(self.position)).take(1)

    def _present(self) -> Bool:
        return self.position != _LeastPosition.empty()

    def run[*Xs: Sized & Movable & Deinitable](
        self, *inputs: *Xs,
    ) raises -> Optional[Scalar[_Arguments[*Xs].Result[Self.N]]]:
        def read() raises {imm} -> Scalar[_Arguments[*Xs].Result[Self.N]]:
            var one = self._one().run(*inputs)
            return rebind_var[Scalar[_Arguments[*Xs].Result[Self.N]]](one[0])

        return _when_present(self._present(), read)


def _equal[T: Copyable & Deinitable & Equatable](var a: T, var b: T) -> Bool:
    return a == b


@fieldwise_init
struct _Empty[N: _Node](_HostTerminal):
    comptime _Answer[C: _Natural] = Bool
    var length: _Counting[Plan[Self.N]]

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        return rebind_var[O](self.length.run(*inputs) == 0)


@fieldwise_init
struct _Extreme[N: _Node, F: Unary & Copyable, largest: Bool](_HostTerminal):
    comptime _Answer[C: _Natural] = Optional[Self.F.Arg]
    var parent: Self.N
    var key: Self.F

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        from fp.iteration import min_by, max_by
        from fp.iteration._views import _apply_independent
        comptime T = Scalar[_Arguments[*Xs].Result[Self.N]]
        comptime K = downcast[Self.F.Out, Comparable & Movable & Deinitable]
        comptime assert Self.F.Arg == T and Self.F.Error == Never
        var values = rebind_var[List[T]](Plan(self.parent.copy()).run(*inputs))

        def project(x: T) {imm self} -> K:
            return rebind_var[K](_apply_independent(self.key, x))

        comptime if Self.largest:
            return rebind_var[O](max_by(values^, project))
        else:
            return rebind_var[O](min_by(values^, project))


# The factory, validation and pull loop belong to the one-row job.
@fieldwise_init
struct _Whole[N: _Node, C: Fold, make: def() thin -> C](_HostTerminal):
    var rows: _Rows[Self.N, _FoldRows[Self.C, Self.make]]
    comptime _Answer[T: _Natural] = Self.C.Out

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        var values = self.rows.run(*inputs)
        return rebind_var[O](values.pop())


@fieldwise_init
struct _Endpoint[N: _Node, last: Bool](_HostTerminal):
    comptime _Answer[C: _Natural] = Optional[C.Item[Self.N]]
    var parent: Self.N

    def _length(self) -> _Counting[Plan[Self.N]]:
        return Plan(self.parent.copy()).count()

    def _at(self, n: Int) -> _Pick[Self.N]:
        var i = (n - 1 if Self.last else 0)
        return _Pick(Plan(self.parent.copy()), Int64(i) if n else _LeastPosition.empty())

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        return rebind_var[O](self._at(self._length().run(*inputs)).run(*inputs))


@fieldwise_init
struct _Match[N: _Node, P: Unary & Copyable, F: Unary & Copyable](_HostTerminal):
    comptime _Answer[C: _Natural] = Optional[Self.F.Out]
    var query: _Query[Self.N, Self.P, Self.F]

    def _index(self) -> _Positions[Self.N, Self.P, True]:
        return _positions[True](self.query.parent, self.query.predicate)

    def _at(self, i: Int64) -> _Pick[_Map[Self.N, Self.F]]:
        return _Pick(Plan(self.query.parent.copy()).map(self.query.projection.copy()), i)

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Return the first accepted projection, if present."""
        return rebind_var[O](self._at(self._index().run(*inputs)).run(*inputs))


@fieldwise_init
struct _Cut[N: _Node, P: Unary & Copyable, keep: Bool](_HostTerminal):
    comptime _Answer[C: _Natural] = C.Write[_Slice[Self.N]].Out
    var parent: Self.N
    var predicate: Self.P

    def _end(self) -> _Positions[Self.N, Self.P, False]:
        return _positions[False](self.parent, self.predicate)

    def _part(self, end: Int64) -> Plan[_Slice[Self.N]]:
        var plan = Plan(self.parent.copy())
        comptime if Self.keep:
            return plan^.take(Int(end))
        else:
            return plan^.drop(Int(end))

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        """Collect the retained positions in their original order."""
        return rebind_var[O](self._part(self._end().run(*inputs)).run(*inputs))


comptime _OptionalQuery[N: _Node, F: Unary & Copyable, T: Movable & Deinitable] = _Query[
    N, _After[F, type_of(_stage[_present[T]]())], _After[F, type_of(_stage[_payload[T]]())],
]


def _invert(var value: Bool) -> Bool:
    return not value


def _ok[Y: Movable & Deinitable, E: Movable & Deinitable](var value: _Outcome[Y, E]) -> Optional[Y]:
    return value^.to_optional()


def _err[Y: Movable & Deinitable, E: Movable & Deinitable](var value: _Outcome[Y, E]) -> Optional[E]:
    return value^.swap().to_optional()


@fieldwise_init
struct _Partition[L: ArrayJob, R: ArrayJob](_HostTerminal):
    comptime _Answer[C: _Natural] = Tuple[Self.L._Default[C].Out, Self.R._Default[C].Out]
    var left: Self.L
    var right: Self.R

    def run[
        *Xs: Sized & Movable & Deinitable, O: Movable & Deinitable = Self._Answer[_Arguments[*Xs]],
    ](self, *inputs: *Xs) raises -> O:
        var executor = Executor()
        return rebind_var[O]((executor.run(self.left, *inputs), executor.run(self.right, *inputs)))


comptime _Split[N: _Node, P: Unary & Copyable] = _Partition[
    _Query[N, P, _Pass[P.Arg]], _Query[N, _After[P, type_of(_stage[_invert]())], _Pass[P.Arg]]
]
comptime _Routed[N: _Node, F: Unary & Copyable, Y: Movable & Deinitable, E: Movable & Deinitable] = _Partition[
    _OptionalQuery[N, _After[F, type_of(_stage[_ok[Y, E]]())], Y],
    _OptionalQuery[N, _After[F, type_of(_stage[_err[Y, E]]())], E],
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

    def chain[R: _Node](deinit self, var other: Plan[R]) -> Plan[_Join[Self.N, R, True]]:
        """Read two vectors of the same element type in order.

        Parameters:
            R: The second producer.

        Args:
            other: The job supplying the suffix.

        Returns:
            One lazy plan. Its combined length must fit Int.

        Examples:
            ```mojo
            var joined = indexed().drop(2).chain(indexed().take(2))
            assert_equal(joined.run(xs), [Int32(0), 7, -1, 3])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return Plan(_Join[Self.N, R, True](self^._take(), other^._take()))

    def align_with[
        A: Movable & Deinitable, B: Movable & Deinitable, Y: Movable & Deinitable,
        R: _Node, //, f: def(var Optional[A], var Optional[B]) thin -> Y,
    ](deinit self, var other: Plan[R]) -> Plan[_Map[_Join[Self.N, R, False], Tupled[type_of(_stage[f]())]]]:
        """Combine values to the longer input length, passing None for a missing side.

        Parameters:
            A: Left element.
            B: Right element.
            Y: Result element.
            R: Right producer.
            f: Pure, total binary operation on optional inputs.

        Args:
            other: The right job.

        Returns:
            A plan with one result per aligned position.

        Examples:
            ```mojo
            var padded = indexed().align_with[coalesce](indexed().take(2))
            assert_equal(padded.run(xs), [Int32(-2), 6, 0, 7])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.align_with(other^, _stage[f]())

    def align_with[R: _Node, F: Binary & Copyable](
        deinit self, var other: Plan[R], var operation: F,
    ) -> Plan[_Map[_Join[Self.N, R, False], Tupled[F]]]:
        """Align two vectors and combine their optional values with a reusable stage.

        Parameters:
            R: Right producer.
            F: Binary stage type.

        Args:
            other: The right job.
            operation: A pure operation receiving two optional values.

        Returns:
            A plan retaining positions from both inputs.

        Examples:
            ```mojo
            var aligned = indexed().take(1).align_with(indexed(), stage[coalesce]())
            assert_equal(aligned.run(xs), [Int32(-2), 3, 0, 7])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        var both = Plan(_Join[Self.N, R, False](self^._take(), other^._take()))
        return both^.map(tupled(operation^))

    def first(deinit self) -> _Endpoint[Self.N, False]:
        """Read the first scalar if the bound vector has any positions.

        Returns:
            A job returning an optional host scalar.

        Examples:
            ```mojo
            var first_item = indexed().first()
            assert_equal(first_item.run(xs), Optional(Int32(-1)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Endpoint[Self.N, False](self^._take())

    def last(deinit self) -> _Endpoint[Self.N, True]:
        """Read the last scalar if the bound vector has any positions.

        Returns:
            A job returning an optional host scalar.

        Examples:
            ```mojo
            var last_item = indexed().last()
            assert_equal(last_item.run(xs), Optional(Int32(7)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Endpoint[Self.N, True](self^._take())

    def is_empty(deinit self) -> _Empty[Self.N]:
        """Check whether the bound vector has zero positions.

        Returns:
            A Boolean job that only needs the validated length.

        Examples:
            ```mojo
            var no_values = indexed().take(0).is_empty()
            assert_equal(no_values.run(xs), True)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Empty(self^.count())

    def contains[T: Copyable & Deinitable & Equatable](
        deinit self, value: T,
    ) -> _Truth[Self.N, type_of(_stage[_equal[T]](value)), True]:
        """Test membership with native equality.

        Parameters:
            T: The comparable element type.

        Args:
            value: A value to look for.

        Returns:
            A Boolean job. It can compare all positions.

        Examples:
            ```mojo
            var has_zero = indexed().contains(Int32(0))
            assert_equal(has_zero.run(xs), True)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.any(_stage[_equal[T]](value))

    def count_where[
        A: Movable & Deinitable, //, f: def(var A) thin -> Bool,
    ](deinit self) -> _Counting[_Query[Self.N, type_of(_stage[f]()), _Pass[type_of(_stage[f]()).Arg]]]:
        """Count the positions satisfying a predicate.

        Parameters:
            A: Input element.
            f: A pure, total static function.

        Returns:
            A reusable scalar job.

        Examples:
            ```mojo
            var count_where_static = indexed().count_where[above_zero]()
            assert_equal(count_where_static.run(xs), 2)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.count_where(_stage[f]())

    def count_where[F: Unary & Copyable](deinit self, var operation: F) -> _Counting[_Query[Self.N, F, _Pass[F.Arg]]]:
        """Count the positions satisfying a predicate.

        Parameters:
            F: The reusable stage type.

        Args:
            operation: A pure, total stage.

        Returns:
            A reusable scalar job.

        Examples:
            ```mojo
            var count_where_stage = indexed().count_where(Above(Int32(0)))
            assert_equal(count_where_stage.run(xs), 2)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.filter(operation^).count()

    def sum_by[
        A: Movable & Deinitable, Y: Movable & Deinitable, //, f: def(var A) thin -> Y,
    ](deinit self) -> _Summing[_Map[Self.N, type_of(_stage[f]())]]:
        """Sum integral projections. Every subset sum must fit.

        Parameters:
            A: Input element.
            Y: Projected element.
            f: A pure, total static function.

        Returns:
            A reusable scalar job.

        Examples:
            ```mojo
            var sum_by_static = indexed().sum_by[double]()
            assert_equal(sum_by_static.run(xs), Int32(18))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.sum_by(_stage[f]())

    def sum_by[F: Unary & Copyable](deinit self, var operation: F) -> _Summing[_Map[Self.N, F]]:
        """Sum integral projections. Every subset sum must fit.

        Parameters:
            F: The reusable stage type.

        Args:
            operation: A pure, total stage.

        Returns:
            A reusable scalar job.

        Examples:
            ```mojo
            var sum_by_stage = indexed().sum_by(stage[double]())
            assert_equal(sum_by_stage.run(xs), Int32(18))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.map(operation^).sum()

    def fold_map[
        A: Movable & Deinitable, Y: Movable & Deinitable, //, M: ParallelMonoid, f: def(var A) thin -> Y,
    ](deinit self) -> _Rows[_Map[Self.N, type_of(_stage[f]())], _CombineAll[M]]:
        """Project each item and combine the results in input order.

        Parameters:
            A: Input element.
            Y: Projected element.
            M: A parallel monoid for projected values.
            f: A pure, total static function.

        Returns:
            A reusable scalar job.

        Examples:
            ```mojo
            var fold_map_static = indexed().fold_map[Sum, square]()
            assert_equal(fold_map_static.run(xs), Int32(30))
            ```

        See also:
            `docs/examples/array_rows.mojo`
        """
        return self^.fold_map[M](_stage[f]())

    def fold_map[F: Unary & Copyable, //, M: ParallelMonoid](deinit self, var operation: F) -> _Rows[_Map[Self.N, F], _CombineAll[M]]:
        """Project each item and combine the results in input order.

        Parameters:
            F: The reusable stage type.
            M: A parallel monoid for projected values.

        Args:
            operation: A pure, total stage.

        Returns:
            A reusable scalar job.

        Examples:
            ```mojo
            var fold_map_stage = indexed().fold_map[Sum](stage[square]())
            assert_equal(fold_map_stage.run(xs), Int32(30))
            ```

        See also:
            `docs/examples/array_rows.mojo`
        """
        return self^.map(operation^).combine_all[M]()

    def min_by[
        A: Movable & Deinitable, Y: Movable & Deinitable, //, f: def(var A) thin -> Y,
    ](deinit self) -> _Extreme[Self.N, type_of(_stage[f]()), False]:
        """Return the first item with the least key.

        The key must define a total order. Floating keys must be finite.

        Parameters:
            A: Input scalar.
            Y: Key scalar.
            f: A pure, total projection.

        Returns:
            A job returning the original host scalar or None on empty input.

        Examples:
            ```mojo
            var min_by_static = indexed().min_by[magnitude]()
            assert_equal(min_by_static.run(xs), Optional(Int32(0)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.min_by(_stage[f]())

    def min_by[F: Unary & Copyable](deinit self, var key: F) -> _Extreme[Self.N, F, False]:
        """Return the first item with the least key.

        The key must define a total order. Floating keys must be finite.

        Parameters:
            F: The reusable projection type.

        Args:
            key: A pure, total key function.

        Returns:
            A job returning the original host scalar or None on empty input.

        Examples:
            ```mojo
            var min_by_stage = indexed().min_by(stage[magnitude]())
            assert_equal(min_by_stage.run(xs), Optional(Int32(0)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Extreme[Self.N, F, False](self^._take(), key^)

    def max_by[
        A: Movable & Deinitable, Y: Movable & Deinitable, //, f: def(var A) thin -> Y,
    ](deinit self) -> _Extreme[Self.N, type_of(_stage[f]()), True]:
        """Return the first item with the greatest key.

        The key must define a total order. Floating keys must be finite.

        Parameters:
            A: Input scalar.
            Y: Key scalar.
            f: A pure, total projection.

        Returns:
            A job returning the original host scalar or None on empty input.

        Examples:
            ```mojo
            var max_by_static = indexed().max_by[magnitude]()
            assert_equal(max_by_static.run(xs), Optional(Int32(7)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.max_by(_stage[f]())

    def max_by[F: Unary & Copyable](deinit self, var key: F) -> _Extreme[Self.N, F, True]:
        """Return the first item with the greatest key.

        The key must define a total order. Floating keys must be finite.

        Parameters:
            F: The reusable projection type.

        Args:
            key: A pure, total key function.

        Returns:
            A job returning the original host scalar or None on empty input.

        Examples:
            ```mojo
            var max_by_stage = indexed().max_by(stage[magnitude]())
            assert_equal(max_by_stage.run(xs), Optional(Int32(7)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Extreme[Self.N, F, True](self^._take(), key^)

    def partition[A: Movable & Deinitable, //, p: def(var A) thin -> Bool](
        deinit self,
    ) -> _Split[Self.N, type_of(_stage[p]())]:
        """Collect matches and misses in their original order.

        Parameters:
            A: Input scalar.
            p: A pure, total predicate that can be repeated.

        Returns:
            A pair of stable selections, matches first.

        Examples:
            ```mojo
            var split = indexed().partition[above_zero]()
            var (yes, no) = split.run(xs)
            assert_equal(yes, [Int32(3), 7])
            assert_equal(no, [Int32(-1), 0])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.partition(_stage[p]())

    def partition[P: Unary & Copyable](deinit self, var predicate: P) -> _Split[Self.N, P]:
        """Partition with two complementary selections. The test can run twice.

        Parameters:
            P: The reusable stage type.

        Args:
            predicate: A pure, total predicate.

        Returns:
            A pair of stable selections, matches first.

        Examples:
            ```mojo
            var split_again = indexed().partition(Above(Int32(0)))
            var (yes_again, _) = split_again.run(xs)
            assert_equal(yes_again, yes)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        var accepted = Plan(self._node.copy()).filter(predicate.copy())
        var rejected = self^.filter(_After(predicate^, _stage[_invert]()))
        return _Partition(accepted^, rejected^)

    def partition_map[
        A: Movable & Deinitable, Y: Movable & Deinitable, E: Movable & Deinitable,
        //, route: def(var A) thin -> _Outcome[Y, E],
    ](deinit self) -> _Routed[Self.N, type_of(_stage[route]()), Y, E]:
        """Collect the Ok and Err payloads of a repeated, pure classification.

        Parameters:
            A: Input scalar.
            Y: Success scalar.
            E: Error scalar.
            route: The classifier. It can run more than once for an item.

        Returns:
            Separate success and error sequences, each in input order.

        Examples:
            ```mojo
            var routed = indexed().partition_map[route]()
            var (accepted, rejected) = routed.run(xs)
            assert_equal(accepted, [Int64(3), 7])
            assert_equal(rejected, [Int32(-1), 0])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        var yes = Plan(self._node.copy()).filter_map(_After(_stage[route](), _stage[_ok[Y, E]]()))
        var no = self^.filter_map(_After(_stage[route](), _stage[_err[Y, E]]()))
        return _Partition(yes^, no^)

    def find[A: Movable & Deinitable, //, f: def(var A) thin -> Bool](
        deinit self,
    ) -> _Match[Self.N, type_of(_stage[f]()), _Pass[A]]:
        """Return the first matching item or None.

        Indexed searches may evaluate every position and repeat a match.

        Parameters:
            A: Input item type.
            f: Pure, total, repeatable function.

        Returns:
            A reusable job returning an optional host scalar.

        Examples:
            ```mojo
            var located = indexed().find[above_zero]()
            assert_equal(located.run(xs), Optional(Int32(3)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.find(_stage[f]())

    def find[F: Unary & Copyable](
        deinit self, var stage: F,
    ) -> _Match[Self.N, F, _Pass[F.Arg]]:
        """Return the first matching item or None.

        Indexed searches may evaluate every position and repeat a match.

        Parameters:
            F: Copyable unary stage type.

        Args:
            stage: Pure, total, repeatable operation.

        Returns:
            A reusable job returning an optional host scalar.

        Examples:
            ```mojo
            var match_stage = indexed().find(Above(Int32(0)))
            assert_equal(match_stage.run(xs), Optional(Int32(3)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Match(self^.filter(stage^))

    def find_map[A: Movable & Deinitable, B: Movable & Deinitable, //, f: def(var A) thin -> Optional[B]](
        deinit self,
    ) -> _Match[
        Self.N, _OptionalQuery[Self.N, type_of(_stage[f]()), B]._Test,
        _OptionalQuery[Self.N, type_of(_stage[f]()), B]._Project,
    ]:
        """Return the first present projection or None.

        Indexed searches may evaluate every position and repeat a match.

        Parameters:
            A: Input item type.
            B: Projected item type.
            f: Pure, total, repeatable function.

        Returns:
            A reusable job returning an optional host scalar.

        Examples:
            ```mojo
            var mapped = indexed().find_map[positive]()
            assert_equal(mapped.run(xs), Optional(Int32(3)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.find_map(_stage[f]())

    def find_map[F: Unary & Copyable](
        deinit self, var stage: F,
    ) -> _Match[
        Self.N, _OptionalQuery[Self.N, F, _OptionalElement[F.Out]]._Test,
        _OptionalQuery[Self.N, F, _OptionalElement[F.Out]]._Project,
    ] where F.Out == Optional[_OptionalElement[F.Out]] and F.Error == Never:
        """Return the first present projection or None.

        Indexed searches may evaluate every position and repeat a match.

        Parameters:
            F: Copyable unary stage type.

        Args:
            stage: Pure, total, repeatable operation.

        Returns:
            A reusable job returning an optional host scalar.

        Examples:
            ```mojo
            var mapped_stage = indexed().find_map(stage[positive]())
            assert_equal(mapped_stage.run(xs), Optional(Int32(3)))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Match(self^.filter_map(stage^))

    def take_while[A: Movable & Deinitable, //, f: def(var A) thin -> Bool](
        deinit self,
    ) -> _Cut[Self.N, type_of(_stage[f]()), True]:
        """Keep the longest initial run of matches.

        Indexed searches may evaluate every position and repeat a match.

        Parameters:
            A: Input item type.
            f: Pure, total, repeatable function.

        Returns:
            A reusable job returning the retained vector.

        Examples:
            ```mojo
            var prefix = indexed().drop(1).take_while[above_zero]()
            assert_equal(prefix.run(xs), [Int32(3)])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.take_while(_stage[f]())

    def take_while[F: Unary & Copyable](
        deinit self, var stage: F,
    ) -> _Cut[Self.N, F, True]:
        """Keep the longest initial run of matches.

        Indexed searches may evaluate every position and repeat a match.

        Parameters:
            F: Copyable unary stage type.

        Args:
            stage: Pure, total, repeatable operation.

        Returns:
            A reusable job returning the retained vector.

        Examples:
            ```mojo
            var prefix_stage = indexed().drop(1).take_while(Above(Int32(0)))
            assert_equal(prefix_stage.run(xs), [Int32(3)])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Cut[Self.N, F, True](self._node^, stage^)

    def drop_while[A: Movable & Deinitable, //, f: def(var A) thin -> Bool](
        deinit self,
    ) -> _Cut[Self.N, type_of(_stage[f]()), False]:
        """Skip the longest initial run of matches.

        Indexed searches may evaluate every position and repeat a match.

        Parameters:
            A: Input item type.
            f: Pure, total, repeatable function.

        Returns:
            A reusable job returning the retained vector.

        Examples:
            ```mojo
            var suffix = indexed().drop(1).drop_while[above_zero]()
            assert_equal(suffix.run(xs), [Int32(0), 7])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.drop_while(_stage[f]())

    def drop_while[F: Unary & Copyable](
        deinit self, var stage: F,
    ) -> _Cut[Self.N, F, False]:
        """Skip the longest initial run of matches.

        Indexed searches may evaluate every position and repeat a match.

        Parameters:
            F: Copyable unary stage type.

        Args:
            stage: Pure, total, repeatable operation.

        Returns:
            A reusable job returning the retained vector.

        Examples:
            ```mojo
            var suffix_stage = indexed().drop(1).drop_while(Above(Int32(0)))
            assert_equal(suffix_stage.run(xs), [Int32(0), 7])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Cut[Self.N, F, False](self._node^, stage^)

    def any[A: Movable & Deinitable, //, p: def(var A) thin -> Bool](
        deinit self,
    ) -> _Truth[Self.N, type_of(_stage[p]()), True]:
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
        return self^.any(_stage[p]())

    def any[P: Unary & Copyable](deinit self, var predicate: P) -> _Truth[Self.N, P, True]:
        """Test whether a reusable predicate accepts at least one item.

        All positions may be read. An empty input gives False.

        Parameters:
            P: A copyable unary stage.

        Args:
            predicate: A pure, total Boolean test on the plan's elements.

        Returns:
            A reusable Boolean reduction.

        Examples:
            ```mojo
            var has_positive = indexed().any(Above(Int32(0)))
            assert_equal(has_positive.run(xs), True)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^._truth[True](predicate^)

    def all[A: Movable & Deinitable, //, p: def(var A) thin -> Bool](
        deinit self,
    ) -> _Truth[Self.N, type_of(_stage[p]()), False]:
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
        return self^.all(_stage[p]())

    def all[P: Unary & Copyable](deinit self, var predicate: P) -> _Truth[Self.N, P, False]:
        """Test whether a reusable predicate accepts every item.

        All positions may be read. An empty input gives True.

        Parameters:
            P: A copyable unary stage.

        Args:
            predicate: A pure, total Boolean test on the plan's elements.

        Returns:
            A reusable Boolean reduction.

        Examples:
            ```mojo
            var all_positive = indexed().all(Above(Int32(0)))
            assert_equal(all_positive.run(xs), False)
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^._truth[False](predicate^)

    def _truth[P: Unary & Copyable, //, some: Bool](deinit self, var predicate: P) -> _Truth[Self.N, P, some]:
        return _Truth[Self.N, P, some](self^.map(_indicator(predicate^)).combine_all[_Logical[some]]())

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

    def reduce_optional[P: ParallelMonoid](deinit self) -> _MaybeTotal[Self.N, P]:
        """Reduce a vector in order, returning None for an empty input.

        An actual reduction equal to the identity remains present. The
        logical length is checked before evaluating any items.

        Parameters:
            P: Permission to regroup adjacent segments of the monoid.

        Returns:
            A job returning an optional host scalar.

        Examples:
            ```mojo
            var maybe = indexed().reduce_optional[Sum]()
            assert_equal(maybe.run(xs), Optional(Int32(10)))
            ```

        See also:
            `docs/examples/array_rows.mojo`
        """
        return _MaybeTotal(self^.reduce[P]())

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

    def fold[C: Fold, //, make_consumer: def() thin -> C](deinit self) -> _Whole[Self.N, C, make_consumer]:
        """Consume one vector in order with a fresh consumer.

        Parameters:
            C: The fold type inferred from the factory.
            make_consumer: A pure, non-raising factory.

        Returns:
            A job returning the consumer's native result, even for empty input.

        Examples:
            ```mojo
            var answer = indexed().fold[total]().run(xs)
            assert_equal(answer, Int32(9))
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return _Whole(self^.fold_rows[make_consumer](1))

    def fold_rows[C: Fold, //, make_consumer: def() thin -> C, parallel: AnyType = NoneType](
        deinit self, rows: Int,
    ) -> _Rows[Self.N, _FoldRows[C, make_consumer, parallel]]:
        """Fold each equal-length row in order with a fresh consumer.

        A row stops pulling positions when its consumer finishes. Empty
        rows still start and finish their consumer. Use a pure, non-raising
        factory returning a scalar, optional scalar, scalar Result or a
        product of such consumers. On a GPU all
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
            make_consumer: A compile-time factory creating fresh consumer state.
            parallel: Optional matching ParallelMonoid for a monoid fold with
                pure, repeatable stages and factory. An ordered tensor reduction
                may regroup neighboring inputs. Match a paired consumer with a
                ProductMonoid of the same branches. Each row finishes once.

        Args:
            rows: A positive row count dividing the number of positions.

        Returns:
            One result per row. Paired consumers keep their native tuples on the host.
        """
        _FoldRows[C, make_consumer, parallel]._check()
        return _Rows(self._node^, _FoldRows[C, make_consumer, parallel](rows))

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

    def map_with_index[
        A: Movable & Deinitable, Y: Movable & Deinitable, //, f: def(var Int, var A) thin -> Y,
    ](deinit self) -> Plan[_WithIndex[Self.N, type_of(_stage[f]())]]:
        """Map a function of the zero-based logical position and value.

        A preceding slice starts at zero. A following slice retains the
        original positions. Matrices use flat row-major positions.

        Parameters:
            A: Input item type.
            Y: Output item type.
            f: Pure function of position and item.

        Returns:
            A reusable plan with the current shape.

        Examples:
            ```mojo
            var numbered = indexed().drop(1).map_with_index[label]()
            assert_equal(numbered.run(xs), [Int32(3), 10, 27])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return self^.map_with_index(_stage[f]())

    def map_with_index[F: Binary & Copyable](deinit self, var stage: F) -> Plan[_WithIndex[Self.N, F]]:
        """Apply a binary stage to each position and item without storing indices.

        Parameters:
            F: Copyable binary stage type.

        Args:
            stage: Pure stage taking an Int position and the current value.

        Returns:
            A reusable plan with the current shape.

        Examples:
            ```mojo
            var tagged = indexed().map_with_index(stage[label]())
            assert_equal(tagged.run(xs), [Int32(-1), 13, 20, 37])
            ```

        See also:
            `docs/examples/array_job.mojo`
        """
        return Plan(_WithIndex(self._node^, stage^))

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
