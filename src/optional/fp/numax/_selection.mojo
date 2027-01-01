"""Use ordinary indexed maps for flags and selected values. NuMax packs positions."""

from fp.callables.protocols import Unary
from fp.callables._static import _stage
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed, _map_independent
from fp.iteration._properties import _NativeScalar, _ScalarDType, _FactInteger
from fp.iteration._lanes import _HasTest
from fp.iteration._selection import _guarded, _ValidGuard
from fp.iteration._selection_plan import _Membership
from fp.iteration._view_facts import _facts
from numax.core import nonzero
from numax.core.rowwise import RowCoord
from numax.core.tensor import Dynamic
from numax.core import TensorLike
from std.builtin.rebind import rebind_var
from ._binding import _tile
from ._placement import _Context, _MetalBelow, _total
from ._read import _dense, _write


def _flag(var keep: Bool) -> Int32:
    return Int32(Int(keep))


def _index(var position: Int64) -> Int:
    return Int(position)


def _check_size(n: Int) raises:
    if n > Int(Int32.max):
        raise Error("selection exceeds the native count range")


def _mask[V: _IndexedView & Copyable, P: Unary & Copyable, //, gpu: Bool](
    ctx: _Context, view: V, predicate: P,
) raises -> Dynamic[.int32, 1]:
    comptime assert V.Element == P.Arg and P.Error == Never and P.Out == Bool
    var matches = _map_independent(view.copy(), predicate.copy())
    var flags = _map_independent(matches^, _stage[_flag]())
    return rebind_var[Dynamic[.int32, 1]](_dense[gpu](ctx, flags))


# Only predicates with an integer test can prove full membership. With
# an opaque predicate, avoid compiling a second device projection.
comptime _CanProve[V: _IndexedView, P: Unary] = (
    _FactInteger[V.Element] and _NativeScalar[V.Element] and _HasTest[P]
)


def _known[V: _IndexedView, P: Unary & Copyable, F: Unary & Copyable](
    view: V, predicate: P, projection: F,
) raises -> Optional[Int]:
    _check_size(len(view))
    if not len(view):
        return Optional(0)
    # The proof is about this view's predicate. A projection can change
    # the scalar type, but cannot change membership after the last guard.
    comptime if _CanProve[V, P]:
        comptime assert _ValidGuard[P, F]
        var rule = _guarded(predicate.copy(), projection.copy())
        return _Membership.for_rule(len(view), rule, _facts(view)).count()
    else:
        return None


def _count[V: _IndexedView & Copyable, P: Unary & Copyable, F: Unary & Copyable, //, gpu: Bool](
    ctx: _Context, view: V, predicate: P, identity_stage: F,
) raises -> Int:
    # NuMax 0.5 reduce_all on Metal can return
    # zero at O0, and at O1 from the first two-pass input size onward.
    comptime if _MetalBelow[gpu, 2]:
        if len(view) >= 65536:
            raise Error("two-pass guarded count on Metal requires -O2 or -O3")
        comptime if _MetalBelow[gpu, 1]:
            if len(view):
                raise Error("nonempty guarded count on Metal requires at least -O1")
    var known = _known(view, predicate, identity_stage)
    if known:
        return known.value()
    var mask = _mask[gpu](ctx, view, predicate)

    # count_nonzero would allocate and fill another flag vector on GPU.
    # Each existing flag is already zero or one and the sum fits Int32.
    def identity[w: Int](flags: SIMD[.int32, w], index: RowCoord[1]) {} -> SIMD[.int32, w]:
        return flags

    return Int(_total[gpu, "sum"](mask, identity))


@fieldwise_init
struct _Matches[can_prove: Bool]:
    var size: Int
    # A uniform decision needs no storage. Otherwise keep the packed
    # indices alive until the gather has completed on the same context.
    var positions: Optional[Dynamic[.int64, 1]]


def _matches[V: _IndexedView & Copyable, P: Unary & Copyable, F: Unary & Copyable, //, gpu: Bool](
    ctx: _Context, view: V, predicate: P, projection: F,
) raises -> _Matches[_CanProve[V, P]]:
    comptime Result = _Matches[_CanProve[V, P]]
    var known = _known(view, predicate, projection)
    if known and (known.value() == 0 or known.value() == len(view)):
        return Result(known.value(), None)
    var mask = _mask[gpu](ctx, view, predicate)
    var indices = nonzero[gpu=gpu](mask)
    var n = indices.size()
    return Result(n, Optional(indices^))


def _project[
    V: _IndexedView & Copyable, F: Unary & Copyable, O: TensorLike, can_prove: Bool, //, gpu: Bool,
](ctx: _Context, view: V, matches: _Matches[can_prove], projection: F, mut out: O) raises:
    comptime assert _NativeScalar[F.Out], "selection requires a scalar projection"
    comptime assert V.Element == F.Arg and F.Error == Never
    if not matches.size:
        return
    comptime if can_prove:
        if not matches.positions:
            var direct = _map_independent(view.copy(), projection.copy())
            _write[gpu](ctx, direct, out)
            return
    # NuMax guarantees in-range ascending positions. Reindex before
    # applying the projection so rejected inputs never reach it.
    var positions = _map_independent(_tile(matches.positions.value()), _stage[_index]())
    var selected = _Reindexed(view.copy(), positions^)
    var projected = _map_independent(selected^, projection.copy())
    _write[gpu](ctx, projected, out)
