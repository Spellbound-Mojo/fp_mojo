"""Choose a host traversal only after a typed query needs input values."""

from std.builtin.rebind import rebind_var
from std.sys import simd_width_of
from std.sys.info import size_of
from ._exact_addition import _ExactAddition
from ._masked import _Batches
from ._packs import _pack_width
from ._selection_count import _selection_count
from ._queries import _Query, _SelectionStrategy
from ._selection import _SelectionRule
from ._selection_plan import _Membership
from ._sources import _IndexedView
from ._selection_views import _Selection


@inline(.always)
def _use_packs[dtype: DType, w: SIMDLength](n: Int) -> Bool:
    """A partial pack needs more preceding work to pay for the tail."""
    comptime if w == 1:
        return False
    elif simd_width_of[dtype]() * size_of[Scalar[dtype]]() != 32:
        # The short-input thresholds were measured on 32-byte vectors.
        return n >= 1024
    else:
        return n >= 256 or (n >= 128 and n % w == 0)


struct _CPU[V: _IndexedView, R: _SelectionRule](_SelectionStrategy):
    """Choose separately for each consumer of the same borrowed positions."""
    comptime Source = Self.V
    comptime Rule = Self.R
    comptime Positions = _Selection[Self.V, Self.R]
    comptime One = _Batches[1, Self.V, Self.R]

    # Search and rank only inspect membership. A partial projection can
    # still use them. Projecting a mixed pack can require a scalar loop.
    comptime Membership = _pack_width[Self.V, Self.R.Input]()
    comptime Project = (
        min(Self.Membership, simd_width_of[Self.R.Output]()) if Self.R.TotalProjection else 1
    )
    # Bound the cost of widening a projection to an exact accumulator.
    comptime Accumulator = _ExactAddition[Self.R.Output].Accumulator
    comptime Total = Self.Project if Self.Project <= 2 * simd_width_of[Self.Accumulator]() else 1

    @staticmethod
    @inline(.always)
    def count(positions: Self.Positions, plan: _Membership) -> Int:
        return _selection_count[Self](positions, plan)

    @staticmethod
    @inline(.always)
    def first[accepted: Bool](positions: Self.Positions) -> Optional[Scalar[Self.R.Input]]:
        if _use_packs[Self.R.Input, Self.Membership](len(positions)):
            return _Batches[Self.Membership, Self.V, Self.R].first[accepted](positions)
        return Self.One.first[accepted](positions)

    @staticmethod
    @inline(.always)
    def reduce[rank: Bool](positions: Self.Positions) -> Int64:
        comptime width = Self.Membership if rank else Self.Total
        if _use_packs[Self.R.Input, width](len(positions)):
            return _Batches[width, Self.V, Self.R].reduce[rank](positions)
        return Self.One.reduce[rank](positions)

    @staticmethod
    @inline(.always)
    def scan(positions: Self.Positions, mut output: List[Int64]) -> Int64:
        # A positional prefix carries a dependency between adjacent packs.
        return Self.One.scan(positions, output)

    @staticmethod
    @inline(.always)
    def compact(positions: Self.Positions, mut output: List[Scalar[Self.R.Output]]) -> Int:
        if _use_packs[Self.R.Input, Self.Project](len(positions)):
            return _Batches[Self.Project, Self.V, Self.R].compact(positions, output)
        return Self.One.compact(positions, output)


def _cpu[V: _IndexedView, T: Movable & Deinitable, R: _SelectionRule](
    var positions: _Selection[V, R, T]
) -> _Query[_CPU[V, R]] where V.Element == Scalar[R.Input] and T == Scalar[R.Output]:
    """Keep one owner. Logical proofs and output checks precede dispatch."""
    # Infer the native payload independently before checking its equality.
    # Mojo 1.3 cannot infer R through the Optional's associated output dtype.
    comptime Query = _Query[_CPU[V, R]]
    return Query(rebind_var[Query.Positions](positions^))
