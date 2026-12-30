"""Borrow an expression for one synchronous terminal."""

from std.builtin.rebind import rebind_var
from fp._internal.errors import _propagate_error
from fp._internal.native_collections import _TrivialArrayElement
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from fp.callables._scan import _Carry
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.iteration._cpu_lanes import _write_map
from fp.iteration._lanes import _Keep
from fp.iteration._packs import _pack_width
from fp.iteration._pack_policy import _use_packs
from fp.iteration._placement import _Backend
from fp.iteration._evaluation import _Evaluation
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._selection import _SelectionRule, _Guarded
from fp.callables.protocols import Unary
from fp.iteration._view_terminals import _indexed_combine
from ._terminals import Count, Compact, Dense, Reduction, Prefix, Scan, _position, _width, _require_slots
from ._expression import Expression
from fp.iteration._cpu_selection import _CPU
from .indexed import Indexed, Selection, _borrow


def run[V: _IndexedView, P: Unary & Copyable, F: Unary & Copyable](job: Selection[V, P, F], request: Count) -> Int:
    """Evaluate a terminal synchronously using caller-owned host storage.

    Selections return their valid length. Dense writes, prefixes and scans
    preserve the suffix of every output. A reduction returns its value.
    Keep the source stable and all destinations disjoint. Row operations
    require one final slot per row and one output slot per input.

    Parameters:
        V: The inferred host view.
        P: The membership predicate.
        F: The retained projection.

    Args:
        job: A borrowed host job.
        request: The logical result to produce.

    Returns:
        The number of matches for a count request.
    """
    return job.count()


def run[V: _IndexedView, P: Unary & Copyable, F: Unary & Copyable](
    job: Selection[V, P, F], request: Compact, mut output: List[Scalar[_Guarded[P, F].Output]],
) raises -> Int:
    """Compact into a full-capacity list and return the number written."""
    return job.compact(output)


def run[V: _IndexedView](
    job: Expression[Indexed[V]], request: Dense, mut output: List[V.Element],
) raises:
    """Materialize the dense domain after checking destination capacity."""
    _dense(job, Span(output))


def _dense[V: _IndexedView, o: MutOrigin](
    job: Expression[Indexed[V]], output: Span[V.Element, o], backend: _Backend = .unavailable,
) raises:
    comptime if _NativeScalar[V.Element]:
        comptime dtype = _ScalarDType[V.Element]
        comptime width = _pack_width[V, dtype]()
        var out = rebind[Span[Scalar[dtype], o]](output)
        if backend == .simd or (
            backend == .unavailable and _use_packs[dtype, width](job._binding._view)
        ):
            _write_map[width](job._binding._view, _Keep[dtype](), out)
        else:
            _write_map[1](job._binding._view, _Keep[dtype](), out)
    else:
        _require_slots(len(job), len(output))
        for i in range(len(job)):
            output[i] = job._binding._view._read(i)


def run[V: _IndexedView, P: ParallelMonoid](
    job: Expression[Indexed[V]], request: Reduction[P],
) raises -> P.Algebra.Value where V.Element == P.Algebra.Value:
    """Combine a nonempty expression without rearranging operands."""
    _require_reduction(len(job))
    return _reduce(job, request)


def _require_reduction(n: Int) raises:
    if not n:
        raise Error("reduction requires a nonempty expression")


def _reduce[V: _IndexedView, P: ParallelMonoid](
    job: Expression[Indexed[V]], request: Reduction[P], backend: _Backend = .unavailable,
) raises -> P.Algebra.Value where V.Element == P.Algebra.Value:
    # The request boundary has enforced its empty-input contract.
    _check_parallel[P]()
    try:
        comptime if _NativeScalar[V.Element]:
            comptime dtype = _ScalarDType[V.Element]
            comptime width = _pack_width[V, dtype]()
            if backend == .simd or (backend == .unavailable and _use_packs[dtype, width](job._binding._view)):
                return _indexed_combine[P.Algebra, V, width](job._binding._view)
        return _indexed_combine[P.Algebra](job._binding._view)
    except error:
        comptime assert type_of(error) == Never
        _propagate_error[Never](error^)


def _validate_rows(n: Int, rows: Int, finals: Int, outputs: Int) raises -> Int:
    var width = _width(n, rows)
    _require_slots(rows, finals)
    _require_slots(n, outputs)
    return width


def run[V: _IndexedView, P: ParallelMonoid, reverse: Bool, exclusive: Bool](
    job: Expression[Indexed[V]], request: Prefix[P, reverse, exclusive],
    mut final: List[V.Element], mut output: List[V.Element],
) raises where V.Element == P.Algebra.Value and conforms_to(V.Element, Copyable):
    """Write every inclusive or exclusive prefix and each complete row total."""
    _check_parallel[P]()
    comptime assert _TrivialArrayElement[V.Element], "prefix snapshots must be unobservable"
    var width = _validate_rows(len(job), request.rows, len(final), len(output))
    # The view and algebra spell the same type through different aliases.
    # Rebind preserves ownership after the equality in the signature.
    try:
        for row in range(request.rows):
            var acc = P.Algebra.empty()
            for i in range(width):
                var j = row * width + _position[reverse](i, width)
                comptime if exclusive:
                    output[j] = rebind[V.Element](acc).copy()
                var x = rebind_var[P.Algebra.Value](job._binding._view._read(j))
                comptime if reverse:
                    acc = P.Algebra.combine(x^, acc^)
                else:
                    acc = P.Algebra.combine(acc^, x^)
                comptime if not exclusive:
                    output[j] = rebind[V.Element](acc).copy()
            final[row] = rebind_var[V.Element](acc^)
    except error:
        comptime assert type_of(error) == Never
        _propagate_error[Never](error^)


def run[
    V: _IndexedView, S: _IndexedView, C: Movable & Deinitable, X: Movable & Deinitable,
    Y: Movable & Deinitable, step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool,
](
    job: Expression[Indexed[V]], request: Scan[C, X, Y, step, reverse],
    seeds: Expression[Indexed[S]], mut final: List[C], mut output: List[Y],
) raises where S.Element == C and V.Element == X:
    """Write one ordered emission per input and the final carry per row."""
    var width = _validate_rows(len(job), request.rows, len(final), len(output))
    if len(seeds) != request.rows:
        raise Error("scan requires one seed per sequence")
    for row in range(request.rows):
        var carry = _Carry[C](rebind_var[C](seeds._binding._view._read(row)))
        for i in range(width):
            var j = row * width + _position[reverse](i, width)
            var next = step(carry.take(), rebind_var[X](job._binding._view._read(j)))
            output[j] = carry.replace(next^)
        final[row] = carry.take()


def run[V: _IndexedView](job: Expression[Indexed[V]], request: Count) -> Int:
    """Read the dense length without invoking any stage."""
    return len(job)


def prepare[
    uses: Int, expensive: Bool, V: _IndexedView, T: Copyable & Deinitable, o: MutOrigin,
](
    var job: Expression[Indexed[V]], storage: Span[T, o],
) raises -> Expression[Indexed[
    _SpanView[T, origin_of(o)] if _Evaluation[uses, expensive].Store else V
]] where V.Element == T and _TrivialArrayElement[T]:
    """Materialize repeated expensive work once in caller storage.

    Parameters:
        uses: Positive number of intended traversals.
        expensive: Whether repeating the computation merits storage.
        V: The input view.
        T: Trivial element type.
        o: Storage origin.

    Args:
        job: An owned host expression.
        storage: Disjoint destination for the materialized prefix.

    Returns:
        A borrow of the initialized prefix for expensive repeated work.
        Other cases preserve the original job and leave storage untouched.

    Raises:
        Error: Insufficient initialized slots for materialization.
    """
    comptime Policy = _Evaluation[uses, expensive]
    comptime Ready = Expression[Indexed[_SpanView[T, origin_of(o)] if Policy.Store else V]]
    var plan = Policy(len(job))
    plan.validate(len(storage))
    comptime if Policy.Store:
        _dense(job, rebind[Span[V.Element, o]](storage))
        return rebind_var[Ready](Expression(_borrow(storage[:plan.length])))
    else:
        return rebind_var[Ready](job^)


def _selection[V: _IndexedView, P: Unary & Copyable, F: Unary & Copyable, o: MutOrigin, //, route: _Backend, compact: Bool](
    job: Selection[V, P, F], output: Span[Scalar[_Guarded[P, F].Output], o],
) raises -> Int:
    comptime Query = _CPU[V, _Guarded[P, F], route]
    comptime if compact:
        return Query._compact(job._positions, output)
    else:
        return Query._count(job._positions)


def _selection[V: _IndexedView, P: Unary & Copyable, F: Unary & Copyable, o: MutOrigin, //, compact: Bool](
    job: Selection[V, P, F], backend: _Backend, output: Span[Scalar[_Guarded[P, F].Output], o],
) raises -> Int:
    if backend == .simd:
        return _selection[.simd, compact](job, output)
    return _selection[.scalar, compact](job, output)


def _selection_width[V: _IndexedView, R: _SelectionRule, compact: Bool]() -> SIMDLength:
    return _CPU[V, R].Compact if compact else _CPU[V, R].Membership
