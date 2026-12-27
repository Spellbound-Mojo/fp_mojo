"""Pure, lane-local comparisons and projections shared by host and device."""

from std.builtin.rebind import rebind_var
from std.math import min, max
from ._properties import _FactInteger, _IntFacts, _IntTest, _SelectionInteger, _as_int


trait _LaneOp(Copyable, Deinitable):
    """Preserve width and evaluate each lane independently.

    Operations must be repeatable and free of observable effects. Predicates
    must accept every input, including padding. Projections only need to be
    defined on matches. Opt into speculation only when safe on every input.
    Totality alone proves no order or bounds. Transfer methods must cover
    every possible input in the supplied interval, even for loose bounds.
    Unary fixes the argument type when it is stored. Here each caller
    chooses a width, even within one query. Check device support separately.
    """
    comptime Input: DType
    comptime Output: DType
    comptime Total: Bool = False

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        """Enclose every integer result without calling the operation."""
        return _IntFacts.unknown()

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        """Give an exact integer test on this domain, or decline."""
        return None

    def _preimage(self, test: _IntTest) -> Optional[_IntTest]:
        """Move a result test back to the input only when exactly equivalent."""
        return None

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        ...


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
    var operand: Scalar[Self.Input]

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest.equal(_as_int(self.operand), True))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.ne(self.operand)


@fieldwise_init
struct _AtLeast[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = DType.bool
    var operand: Scalar[Self.Input]

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest(_as_int(self.operand), Int.max, False))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.ge(self.operand)


@fieldwise_init
struct _Greater[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = DType.bool
    var operand: Scalar[Self.Input]

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest(Int.min, _as_int(self.operand), True))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.gt(self.operand)


@fieldwise_init
struct _Keep[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = Self.Input
    comptime Total = True

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        return source.copy()

    def _preimage(self, test: _IntTest) -> Optional[_IntTest]:
        return Optional(test.copy())

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x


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


@inline(.always)
def _check_selection_type[dtype: DType]():
    comptime assert _SelectionInteger[dtype], "selection requires 8-, 16- or 32-bit integers"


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
        _check_selection_type[Self.Input]()
        self.predicate = predicate^
        self.projection = projection^

    def __init__(out self, var predicate: Self.P) where Self.F == _Keep[Self.P.Input]:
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
