"""Combine lane operations into a membership test and guarded projection."""

from std.builtin.rebind import rebind_var
from fp.callables.protocols import Unary
from ._properties import _IntFacts, _IntTest, _SelectionInteger, _ScalarDType
# Keep existing private rule clients working while independent operations
# and fixed-width callers depend only on the lane contract.
from ._lanes import (
    _AtLeast, _AtMost, _BitAnd, _Equal, _Greater, _Keep, _LaneOp, _Less,
    _Maximum, _Minimum, _ScalarLanes, _Then, _Unequal,
)


trait _SelectionRule(Copyable, Deinitable):
    """Test and project independently of layout, with the same laws as _LaneOp."""
    comptime Input: DType
    comptime Output: DType
    comptime TotalProjection: Bool = False

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return None

    def matches[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[DType.bool, w]:
        ...

    def project[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        ...

    @inline(.always)
    def selected(self, x: Scalar[Self.Input]) -> Optional[Scalar[Self.Output]]:
        if self.matches(x):
            return Optional(self.project(x))
        return None

    @inline(.always)
    def projected[w: SIMDLength](
        self, x: SIMD[Self.Input, w], mask: SIMD[DType.bool, w]
    ) -> SIMD[Self.Output, w]:
        """Project a known mask. Give rejected and missing lanes zero weight."""
        comptime if Self.TotalProjection and w > 1:
            return mask.select(self.project(x), 0)
        else:
            if mask.reduce_and():
                return self.project(x)
            var result = SIMD[Self.Output, w]()
            comptime for lane in range(w):
                if mask[lane]:
                    result[lane] = self.project(x[lane])
            return result


@fieldwise_init
struct _MaskedProjection[R: _SelectionRule](_LaneOp):
    """Preserve every position while projecting matches and zeroing misses."""
    comptime Input = Self.R.Input
    comptime Output = Self.R.Output
    # projected guards the partial operation, including on mixed packs.
    comptime Total = True
    var rule: Self.R

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return self.rule.projected(x, self.rule.matches(x))


@inline(.always)
def _check_selection_type[dtype: DType]():
    comptime assert _SelectionInteger[dtype], "selection requires 8-, 16- or 32-bit integers"


@inline(.always)
def _check_predicate[P: _LaneOp]():
    comptime assert P.Output == DType.bool and P.Total, "selection requires a total Boolean predicate"


struct _Rule[P: _LaneOp, F: _LaneOp](_SelectionRule) where (
    P.Output == DType.bool and P.Input == F.Input
):
    """Test and project the original input separately at the caller's width."""
    comptime Input = Self.P.Input
    comptime Output = Self.F.Output
    comptime dtype = Self.Input
    comptime TotalProjection = Self.F.Total
    var predicate: Self.P
    var projection: Self.F

    def __init__(out self, var predicate: Self.P, var projection: Self.F):
        _check_predicate[Self.P]()
        _check_selection_type[Self.Input]()
        self.predicate = predicate^
        self.projection = projection^

    def __init__(out self, var predicate: Self.P) where Self.F == _Keep[Self.P.Input]:
        _check_predicate[Self.P]()
        # Membership alone requires only a lane predicate. The existing
        # two-operand integer rule retains its checked input contract.
        self.predicate = predicate^
        self.projection = rebind_var[Self.F](_Keep[Self.P.Input]())

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        # Only the predicate determines membership, even when the
        # projection would move a value across the comparison threshold.
        return self.predicate._test(source)

    @inline(.always)
    def matches[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[DType.bool, w]:
        return rebind[SIMD[DType.bool, w]](self.predicate(x))

    @inline(.always)
    def project[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        var arg = rebind[SIMD[Self.F.Input, w]](x)
        return rebind[SIMD[Self.Output, w]](self.projection(arg))


@inline(.always)
def _matching[P: _LaneOp](var predicate: P) -> _Rule[P, _Keep[P.Input]] where (
    P.Output == DType.bool
):
    """Keep matching values in the predicate's original input type."""
    return _Rule[P, _Keep[P.Input]](predicate^)


# Give both lane adapters the same symbolic input. Mojo checks _Rule before
# specializing the constructor's equality of the native argument types.
comptime _Predicate[P: Unary & Copyable] = _ScalarLanes[P, _ScalarDType[P.Arg], .bool, True]
comptime _Projection[P: Unary & Copyable, F: Unary & Copyable] = _ScalarLanes[
    F, _ScalarDType[P.Arg], _ScalarDType[F.Out], False
]
comptime _Guarded[P: Unary & Copyable, F: Unary & Copyable] = _Rule[_Predicate[P], _Projection[P, F]]


def _guarded[P: Unary & Copyable, F: Unary & Copyable](
    var predicate: P, var projection: F
) -> _Guarded[P, F] where (
    P.Arg == F.Arg and P.Error == Never and F.Error == Never and P.Out == Bool
):
    """The predicate is total. Only the selected input must admit projection."""
    return _Guarded[P, F](_Predicate[P](predicate^), _Projection[P, F](projection^))
