"""One synchronous array contract and its native scalar and SIMD implementations."""

from std.builtin.rebind import downcast, rebind_var
from fp.callables.protocols import Unary
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._advance import _OwnedElement
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._properties import _ScalarDType, _NativeScalar
from fp.iteration._selection import _ValidGuard
from fp.iteration._placement import _Backend, _Decision, _Exclusion
from ._expression import ArrayBinding, Expression
from ._plan import _Node, ArrayJob, _Natural
from ._terminals import _Seeded, _Result, _Direct, _GuardRequest, Count, Compact, Dense, Reduction, Prefix, Scan
from .indexed import Indexed, indexed
from ._stages import _Pass
from ._actions import _Action, _Length, _Needs, _Write, _Kept, _Fork, _Reduce, _Prefix, _Scan


comptime Exclusion = _Exclusion
"""SIMD eligibility or the reason a scalar traversal is required."""

comptime Backend = _Backend
"""The scalar, SIMD or unavailable outcome of a host request."""


@fieldwise_init
struct Report(Copyable):
    """Host traversal, validated length, temporary bytes and selection proofs."""
    var decision: _Decision
    var simd: Exclusion
    var length: Int
    var scratch_bytes: Int
    var known_count: Optional[Int]
    var _hits: Optional[Int]

    def proven_count(self) -> Optional[Int]:
        """Inspect output cardinality without evaluating the projection.

        Returns:
            The proven count, including for a nonempty compaction that still
            needs its projected values, or None if membership is unknown.
        """
        return self._hits.copy()

    def _require(self) raises -> _Backend:
        if self.decision.backend == .unavailable:
            raise Error("requested execution is unavailable")
        return self.decision.backend


def _describe(n: Int, spec: _Needs, force: Optional[_Backend]) -> Report:
    var known = not spec.needs_input and (not force or force.value() != .simd)
    var reason = Exclusion.eligible if spec.packs else Exclusion.layout
    if known:
        reason = .known
    var decision = _Decision(reason == .eligible, spec.prefer, force)
    return Report(decision^, reason, n, spec.scratch, spec.hits.copy() if known else None, spec.hits.copy())


trait ArraySource(Movable, Deinitable, Sized):
    """A borrowed scalar slot. Keep its storage stable during execution."""
    comptime Host: ArrayBinding & Copyable
    comptime D: DType

    def _host(self) -> Self.Host: ...


@fieldwise_init
struct _Operand[dtype: DType, o: ImmOrigin](ArraySource):
    comptime Host = Indexed[_SpanView[Scalar[Self.dtype], Self.o]]
    comptime D = Self.dtype
    var data: Span[Scalar[Self.dtype], Self.o]

    def __len__(self) -> Int:
        return len(self.data)

    def _host(self) -> Self.Host:
        return indexed(self.data)


def source[dtype: DType, o: ImmOrigin](xs: Span[Scalar[dtype], o]) -> _Operand[dtype, o]:
    """Borrow the exact contiguous host range as one scalar slot."""
    return _Operand(xs)


def source[dtype: DType](xs: List[Scalar[dtype]]) -> _Operand[dtype, origin_of(xs[0])]:
    """Borrow a host list as one slot in a heterogeneous job.

    Parameters:
        dtype: Native scalar element type.

    Args:
        xs: Storage kept stable until execution returns.

    Returns:
        A descriptor borrowing the original storage.
    """
    return source(Span(xs))


comptime _Host[X: ArraySource]: ArrayBinding & Copyable = X.Host


struct _Inputs[*Xs: ArraySource]:
    comptime Binding[N: _Node] = N.Bound[*Self.Xs.Map[_Host]()]
    comptime Result[N: _Node] = _ScalarDType[Self.Binding[N].Element]

    @staticmethod
    def host[N: _Node, *Bs: ArrayBinding & Copyable](
        job: N, args: VariadicPack[False, *Self.Xs], *bound: *Bs,
    ) raises -> Expression[Self.Binding[N]]:
        # Extend the native variadic pack one descriptor at a time, retaining
        # each span's independent origin across the binding boundary.
        comptime i = Bs.length
        comptime if i == Self.Xs.length:
            comptime assert Self.Binding[N] == N.Bound[*Bs]
            return rebind_var[Expression[Self.Binding[N]]](job._bind[*Bs](bound))
        else:
            return Self.host(job, args, *bound, args[i]._host())

# Use the native binding to derive the owned result, even before a list
# has been borrowed. The temporary exists only in type_of. Every actual
# descriptor is formed from its caller's storage by apply below.
comptime _List[X: Movable & Deinitable] = List[Scalar[_ScalarDType[_OwnedElement[X]]]]
comptime _Descriptor[X: Movable & Deinitable]: ArraySource = (
    downcast[X, ArraySource] if conforms_to(X, ArraySource) else type_of(source(_List[X]()))
)


trait _Invocation(Movable, Deinitable):
    comptime Out[A: _Result]: Movable & Deinitable

    def dispatch[J: ArrayJob, A: _Result, *Xs: Movable & Deinitable](
        deinit self, job: J, action: A, *args: *Xs,
    ) raises -> Self.Out[A]:
        return _Arguments[*Xs].apply[0](self^, job._producer(), action, *args)

    def natural[J: ArrayJob, *Xs: Movable & Deinitable](
        deinit self, job: J, *args: *Xs,
    ) raises -> Self.Out[J._Default[_Arguments[*Xs]]]:
        comptime A = J._Default[_Arguments[*Xs]]
        var request = job._natural[_Arguments[*Xs]]()
        comptime if conforms_to(A, _Seeded):
            # Preserve the original seed borrow while adapting only the slots.
            comptime S = downcast[A, _Seeded]
            comptime assert Xs.length > 0, "expected a scan seed list or span first"
            comptime if conforms_to(Xs[0], _SpanInput):
                ref seeds = rebind[downcast[Xs[0], _SpanInput]](args[0])
                return rebind_var[Self.Out[A]](seeds._fp_scan(self^, job._producer(), request, *args))
            else:
                comptime assert Xs[0] == List[S.Carry], "expected a scan seed list or span first"
                var seeds = Span(rebind[List[S.Carry]](args[0]))
                return rebind_var[Self.Out[A]](seeds._fp_scan(self^, job._producer(), request, *args))
        else:
            return self^.dispatch(job, request, *args)

    def direct[J: ArrayJob, T: _Direct, *Xs: Movable & Deinitable](
        deinit self, job: J, request: T, *args: *Xs,
    ) raises -> Self.Out[_Arguments[*Xs].Direct[J._Parent, T]]:
        return self^.dispatch(job, _Arguments[*Xs].Direct[J._Parent, T](), *args)

    def invoke[N: _Node, A: _Result, *Ss: ArraySource](
        mut self, job: N, action: A, *sources: *Ss,
    ) raises -> Self.Out[A]: ...


@fieldwise_init
struct _Evaluate[inspect: Bool](_Invocation):
    comptime Out[A: _Result] = Report if Self.inspect else A.Out
    var force: Optional[_Backend]

    def invoke[N: _Node, A: _Result, *Ss: ArraySource](
        mut self, job: N, action: A, *sources: *Ss,
    ) raises -> Self.Out[A]:
        # Bind exactly once, including for known answers. Invalid slices
        # must still fail before a terminal can skip the element reads.
        var host = _Inputs[*Ss].host(job, sources)
        comptime B = _Inputs[*Ss].Binding[N]
        comptime V = downcast[B._Source, _IndexedView]
        comptime assert B == Indexed[V]
        var spec: _Needs
        comptime if A == _Length:
            spec = _Needs(False, False, 0, len(host), False)
        else:
            spec = rebind[downcast[A, _Action]](action).needs(rebind[Indexed[V]](host._binding)._view)
        var info = _describe(len(host), spec, self.force)
        comptime if Self.inspect:
            return rebind_var[Self.Out[A]](info^)
        else:
            var backend = info._require()
            comptime if A == _Length:
                return rebind_var[Self.Out[A]](info.length)
            else:
                ref consumer = rebind[downcast[A, _Action]](action)
                if info.known_count:
                    return rebind_var[Self.Out[A]](consumer.known(info.known_count.value()))
                return rebind_var[Self.Out[A]](consumer.host(rebind_var[Expression[Indexed[V]]](host^), backend))


# Mojo 1.3 rejects passing a VariadicPack alongside a span borrowed from
# one of its lists. Keep the original arguments variadic while adapting
# each slot, then prepend the borrowed descriptors in reverse call order.
# Each pointer stays inside the call that created its descriptor.
@fieldwise_init
struct _Slot[I: _Invocation, S: ArraySource, o: ImmOrigin](_Invocation):
    comptime Out[A: _Result] = Self.I.Out[A]
    var operation: Self.I
    var item: ImmPointer[Self.S, Self.o]

    def invoke[N: _Node, A: _Result, *Ss: ArraySource](
        mut self, job: N, action: A, *sources: *Ss,
    ) raises -> Self.Out[A]:
        return self.operation.invoke(job, action, self.item[], *sources)


# The element type of an IterableOwned does not expose a span's origin.
# Construct the descriptor where Span still names it, then pass it to
# the same continuation as lists and explicit descriptors.
trait _SpanInput:
    def _fp_scan[I: _Invocation, N: _Node, A: _Result, *Xs: Movable & Deinitable](
        self, var operation: I, job: N, request: A, *args: *Xs,
    ) raises -> I.Out[A]: ...

    def _fp_slot[
        d: DType, i: Int, I: _Invocation, N: _Node, A: _Result, *Xs: Movable & Deinitable,
    ](self, var operation: I, job: N, action: A, *args: *Xs) raises -> I.Out[A]: ...


__extension Span(_SpanInput):
    def _fp_scan[I: _Invocation, N: _Node, A: _Result, *Xs: Movable & Deinitable](
        self, var operation: I, job: N, request: A, *args: *Xs,
    ) raises -> I.Out[A]:
        comptime S = downcast[A, _Seeded]
        comptime T = Span[S.Carry, Self.origin]
        comptime assert Self == T, "scan seed span must match the carry type"
        var action = rebind[S](request).bind[_Arguments[*Xs]](rebind[T](self))
        comptime assert I.Out[A] == I.Out[type_of(action)]
        return rebind_var[I.Out[A]](
            _Arguments[*Xs].apply[1](operation^, job, action, *args)
        )

    def _fp_slot[
        d: DType, i: Int, I: _Invocation, N: _Node, A: _Result, *Xs: Movable & Deinitable,
    ](self, var operation: I, job: N, action: A, *args: *Xs) raises -> I.Out[A]:
        comptime T = Span[Scalar[d], Self.origin]
        comptime assert Self == T, "expected a native scalar span"
        var item = source(rebind[T](self))
        return _Arguments[*Xs].apply[i+1](_Slot(operation^, Pointer(to=item)), job, action, *args)


# Natural and explicit requests construct their typed actions here. Keep
# that resolution outside both the plan and its physical consumers.
struct _Arguments[*Xs: Movable & Deinitable](_Natural):
    comptime Result[N: _Node] = _Inputs[*Self.Xs.Map[_Descriptor]()].Result[N]
    comptime Bound[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ] = _Scan[C, X, Y, step, reverse, o]

    @staticmethod
    def bind[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool, o: ImmOrigin,
    ](request: Scan[C, X, Y, step, reverse], seeds: Span[C, o]) -> Self.Bound[
        C, X, Y, step, reverse, o
    ]:
        return _Scan(request.copy(), seeds)

    comptime Total[P: ParallelMonoid] = _Reduce[P]
    comptime Prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool] = _Prefix[P, reverse, exclusive]

    @staticmethod
    def total[P: ParallelMonoid](request: Reduction[P], allow_empty: Bool) -> Self.Total[P]:
        return _Reduce(request.copy(), allow_empty)

    @staticmethod
    def prefixes[P: ParallelMonoid, reverse: Bool, exclusive: Bool](
        request: Prefix[P, reverse, exclusive],
    ) -> Self.Prefixes[P, reverse, exclusive]:
        return _Prefix(request.copy())

    comptime Length = _Length
    comptime Write[N: _Node] = _Write[Self.Result[N]]
    comptime Keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest] = _Kept[P, F, T == Compact]
    comptime Pair[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool] = _Fork[L, R, expensive]

    @staticmethod
    def keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest](
        predicate: P, projection: F, request: T,
    ) -> Self.Keep[P, F, T]:
        comptime assert T == Count or T == Compact
        # Check the original contract before discarding any unused output.
        comptime assert _ValidGuard[P, F], "selection requires matching non-raising stages"
        comptime if T == Compact:
            return Self.Keep[P, F, T](predicate.copy(), projection.copy(), None)
        else:
            comptime assert _NativeScalar[F.Out], "selection requires a scalar projection"
            return Self.Keep[P, F, T](predicate.copy(), _Pass[P.Arg](), None)

    @staticmethod
    def pair[expensive: Bool, L: Unary & Copyable, R: Unary & Copyable](
        left: L, right: R,
    ) -> Self.Pair[L, R, expensive]:
        return Self.Pair[L, R, expensive](left.copy(), right.copy())

    comptime Direct[N: _Node, T: _Direct]: _Result & Defaultable = (
        Self.Length if T == Count else Self.Write[N]
    )

    @staticmethod
    def apply[i: Int, I: _Invocation, N: _Node, A: _Result](
        var operation: I, job: N, action: A, *args: *Self.Xs,
    ) raises -> I.Out[A]:
        comptime if i == Self.Xs.length:
            return operation.invoke(job, action)
        else:
            comptime X = Self.Xs[i]
            comptime if conforms_to(X, ArraySource):
                ref item = rebind[downcast[X, ArraySource]](args[i])
                return Self.apply[i+1](_Slot(operation^, Pointer(to=item)), job, action, *args)
            elif conforms_to(X, _SpanInput):
                comptime d = _ScalarDType[_OwnedElement[X]]
                return rebind[downcast[X, _SpanInput]](args[i])._fp_slot[d, i](
                    operation^, job, action, *args
                )
            else:
                comptime T = _List[X]
                comptime assert X == T, "expected a scalar list, span or source descriptor"
                var item = source(rebind[T](args[i]))
                return Self.apply[i+1](_Slot(operation^, Pointer(to=item)), job, action, *args)
