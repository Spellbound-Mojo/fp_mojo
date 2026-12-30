"""Lane operations for strategy, law and transport tests."""
from std.math import min, max
from std.builtin.rebind import rebind_var
from fp.callables.protocols import Unary
from fp.iteration._properties import _FactInteger, _IntFacts, _IntTest, _as_int, _TransfersIntFacts
from fp.iteration._lanes import _LaneOp, _Keep
from fp.iteration._selection import _Rule


struct _AtWidth[F: _LaneOp, w: SIMDLength = 1](Unary, Copyable, _TransfersIntFacts):
    """Fix the width for a shared native call. Only total operations stand alone.

    Unary fixes the input and result types when stored. A selection can still call
    the underlying operation at different widths or under a guard.
    """
    comptime Arg = SIMD[Self.F.Input, Self.w]
    comptime Out = SIMD[Self.F.Output, Self.w]
    var op: Self.F

    # An independent call cannot rely on a selection's guard.
    def __init__(out self, var op: Self.F) where Self.F.Total:
        self.op = op^

    @inline(.always)
    def call(self, var arg: Self.Arg) -> Self.Out:
        return self.op(arg)

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        return self.op._transfer(source)


@fieldwise_init
struct _Then[A: _LaneOp, B: _LaneOp](_LaneOp) where A.Output == B.Input:
    """Apply the second operation to the result of the first at any width."""
    comptime Input = Self.A.Input
    comptime Output = Self.B.Output
    comptime Total = Self.A.Total and Self.B.Total
    var first: Self.A
    var second: Self.B

    # A composed operation may pass through a noninteger type. Stop the
    # proof there without constraining execution of the actual operation.
    comptime _IntegerLink = _FactInteger[Scalar[Self.A.Output]]

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        comptime if Self._IntegerLink:
            return self.second._transfer(self.first._transfer(source))
        else:
            return _IntFacts.unknown()

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        comptime if Self._IntegerLink:
            var mapped = self.first._transfer(source)
            var test = self.second._test(mapped)
            if test:
                # Bounds can decide the whole expression even when the first
                # operation has no interval preimage (for example a bit mask).
                var uniform = test.value().uniform(mapped)
                if uniform:
                    return Optional(_IntTest.constant(uniform.value()))
                return self.first._preimage(test.value())
        return None

    def _preimage(self, test: _IntTest) -> Optional[_IntTest]:
        comptime if Self._IntegerLink:
            var inner = self.second._preimage(test)
            if inner:
                return self.first._preimage(inner.value())
        return None

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        # Mojo 1.3 needs these equal DTypes restated at SIMD boundaries.
        # rebind enforces exact type equality without a numeric conversion.
        return self.second(rebind[SIMD[Self.B.Input, w]](self.first(x)))


@fieldwise_init
struct _Less[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = DType.bool
    comptime Total = True
    var operand: Scalar[Self.Input]

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest(_as_int(self.operand), Int.max, True))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.lt(self.operand)


@fieldwise_init
struct _AtMost[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = DType.bool
    comptime Total = True
    var operand: Scalar[Self.Input]

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest(Int.min, _as_int(self.operand), False))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.le(self.operand)


@fieldwise_init
struct _Equal[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = DType.bool
    comptime Total = True
    var operand: Scalar[Self.Input]

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest.equal(_as_int(self.operand)))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.eq(self.operand)


@fieldwise_init
struct _Unequal[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = DType.bool
    comptime Total = True
    var operand: Scalar[Self.Input]

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest.equal(_as_int(self.operand), True))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.ne(self.operand)


@fieldwise_init
struct _Minimum[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = Self.Input
    comptime Total = True
    var operand: Scalar[Self.Input]

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        return source.clamped(Int.min, _as_int(self.operand))

    def _preimage(self, test: _IntTest) -> Optional[_IntTest]:
        return Optional(test.before_clamp(Int.min, _as_int(self.operand)))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return min(x, SIMD[Self.Input, w](self.operand))


@fieldwise_init
struct _Maximum[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = Self.Input
    comptime Total = True
    var operand: Scalar[Self.Input]

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        return source.clamped(_as_int(self.operand), Int.max)

    def _preimage(self, test: _IntTest) -> Optional[_IntTest]:
        return Optional(test.before_clamp(_as_int(self.operand), Int.max))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return max(x, SIMD[Self.Input, w](self.operand))


@fieldwise_init
struct _BitAnd[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = Self.Input
    comptime Total = True
    var operand: Scalar[Self.Input]

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        # Clearing bits can reverse order and merge values. A mask with
        # a clear sign bit still proves a nonnegative upper bound.
        var mask = _as_int(self.operand)
        if mask >= 0:
            return _IntFacts(.unknown, False, 0, mask)
        return _IntFacts.unknown()

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x & self.operand


@inline(.always)
def _matching[P: _LaneOp](var predicate: P) -> _Rule[P, _Keep[P.Input]] where (
    P.Output == DType.bool
):
    """Keep matching values in the predicate's original input type."""
    return _Rule[P, _Keep[P.Input]](predicate^)
