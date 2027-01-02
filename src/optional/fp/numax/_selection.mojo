"""Use ordinary indexed maps for flags and selected values. NuMax packs positions."""

from fp.callables.protocols import Unary
from fp.arrays._terminals import _indicator
from fp.iteration._selection_views import _CanProve, _known_count
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed, _map_independent, _Stride
from fp.iteration._properties import _NativeScalar, _ScalarDType
from numax.core import nonzero
from numax.core.rowwise import RowCoord
from numax.core.tensor import Dynamic, empty_dyn
from numax.core import TensorLike
from std.builtin.rebind import rebind_var
from ._binding import _tile
from ._placement import _Context, _MetalBelow, _total, _total_into, _constant
from ._read import _dense, _fill
from ._results import _Cell


def _check_size(n: Int) raises:
    if n > Int(Int32.max):
        raise Error("selection exceeds the native count range")


def _mask[V: _IndexedView & Copyable, P: Unary & Copyable, //, gpu: Bool](
    ctx: _Context, view: V, predicate: P,
) raises -> Dynamic[.int32, 1]:
    comptime assert V.Element == P.Arg and P.Error == Never and P.Out == Bool
    var flags = _map_independent(view.copy(), _indicator(predicate.copy()))
    return rebind_var[Dynamic[.int32, 1]](_dense[gpu](ctx, flags))


def _count[V: _IndexedView & Copyable, P: Unary & Copyable, //, gpu: Bool, resident: Bool = False](
    ctx: _Context, view: V, predicate: P,
) raises -> (Dynamic[.int32, 1] if resident else Int):
    comptime Out = Dynamic[.int32, 1] if resident else Int
    # NuMax 0.5 reduce_all on Metal can return
    # zero at O0, and at O1 from the first two-pass input size onward.
    comptime if _MetalBelow[gpu, 2]:
        if len(view) >= 65536:
            raise Error("two-pass guarded count on Metal requires -O2 or -O3")
        comptime if _MetalBelow[gpu, 1]:
            if len(view):
                raise Error("nonempty guarded count on Metal requires at least -O1")
    _check_size(len(view))
    var known = _known_count(view, predicate)
    if known:
        comptime if resident:
            return rebind_var[Out](_constant[gpu](ctx, Int32(known.value())))
        else:
            return rebind_var[Out](known.value())
    var mask = _mask[gpu](ctx, view, predicate)

    # count_nonzero would allocate and fill another flag vector on GPU.
    # Each existing flag is already zero or one and the sum fits Int32.
    def identity[w: Int](flags: SIMD[.int32, w], index: RowCoord[1]) {} -> SIMD[.int32, w]:
        return flags

    comptime if resident:
        var out = empty_dyn[.int32, 1](1, ctx=ctx)
        _total_into[gpu, "sum"](out, mask, identity)
        ctx.synchronize()
        return rebind_var[Out](out^)
    else:
        return rebind_var[Out](Int(_total[gpu, "sum"](mask, identity)))


@fieldwise_init
struct _Matches[can_prove: Bool]:
    var size: Int
    # A uniform decision needs no storage. Otherwise keep the packed
    # indices alive until the gather has completed on the same context.
    var positions: Optional[Dynamic[.int64, 1]]

    @staticmethod
    def from_mask[gpu: Bool](mask: Dynamic[.int32, 1]) raises -> Self:
        var indices = nonzero[gpu=gpu](mask)
        var n = indices.size()
        return Self(n, Optional(indices^))


def _matches[V: _IndexedView & Copyable, P: Unary & Copyable, //, gpu: Bool](
    ctx: _Context, view: V, predicate: P,
) raises -> _Matches[_CanProve[V, P]]:
    comptime Result = _Matches[_CanProve[V, P]]
    _check_size(len(view))
    var known = _known_count(view, predicate)
    if known and (known.value() == 0 or known.value() == len(view)):
        return Result(known.value(), None)
    var mask = _mask[gpu](ctx, view, predicate)
    return Result.from_mask[gpu](mask)


# The position buffer must outlive every use of the projected view.
# A uniform decision has no buffer. Its logical domain is either a
# zero-length stride or the original source.
def _selected[
    R: Movable & Deinitable, K: def[A: _IndexedView & Copyable](var A) raises -> R,
    V: _IndexedView & Copyable, F: Unary & Copyable, can_prove: Bool, //,
](view: V, matches: _Matches[can_prove], projection: F, use: K) raises -> R:
    comptime assert _NativeScalar[F.Out], "selection requires a scalar projection"
    comptime assert V.Element == F.Arg and F.Error == Never
    comptime if can_prove:
        if not matches.positions:
            var direct = _Reindexed(view.copy(), _Stride(0, matches.size, 1))
            return use(_map_independent(direct^, projection.copy()))
    # Only accepted positions can reach a possibly partial projection.
    var selected = _Reindexed(view.copy(), _tile(matches.positions.value()))
    return use(_map_independent(selected^, projection.copy()))


def _gather[V: _IndexedView & Copyable, F: Unary & Copyable, can_prove: Bool, //, gpu: Bool](
    ctx: _Context, view: V, matches: _Matches[can_prove], projection: F,
) raises -> Dynamic[_ScalarDType[F.Out], 1]:
    var values = empty_dyn[_ScalarDType[F.Out], 1](matches.size, ctx=ctx)
    _project[gpu](ctx, view, matches, projection, values)
    return values^


def _project[
    V: _IndexedView & Copyable, F: Unary & Copyable, O: TensorLike, can_prove: Bool, //, gpu: Bool,
](ctx: _Context, view: V, matches: _Matches[can_prove], projection: F, mut out: O) raises:
    if not matches.size:
        return

    def write[A: _IndexedView & Copyable](var selected: A) raises {imm ctx, mut out}:
        _fill[gpu](ctx, selected, _Cell(out.tile()))

    _selected(view, matches, projection, write)
