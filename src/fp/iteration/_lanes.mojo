"""Pure, lane-local comparisons and projections shared by host and device."""

from std.math import min, max
from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import MutOpaquePointer
from std.builtin.rebind import downcast, rebind_var
from fp.callables.protocols import Unary
from fp.callables._receiver import _unary_shared_as
from ._properties import _FactInteger, _IntFacts, _IntTest, _as_int, _TransfersIntFacts


trait _LaneOp(Copyable, Deinitable, _TransfersIntFacts):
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

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        """Give an exact integer test on this domain, or decline."""
        return None

    def _preimage(self, test: _IntTest) -> Optional[_IntTest]:
        """Move a result test back to the input only when exactly equivalent."""
        return None

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        ...


@fieldwise_init
struct _ScalarLanes[F: Unary & Copyable, input: DType, output: DType, total: Bool](
    _LaneOp, _ScalarFields where conforms_to(F, _ScalarFields),
):
    """Lift an independent scalar stage without promising vector execution.

    Only a total stage may see rejected positions or padding. Native Bool
    results become mask lanes. Scalar results keep their exact element type.
    """
    comptime Input = Self.input
    comptime Output = Self.output
    comptime Total = Self.total
    var stage: Self.F

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        comptime if conforms_to(Self.F, _Comparison):
            return rebind[downcast[Self.F, _Comparison]](self.stage)._test(source)
        return None

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        comptime assert Self.F.Error == Never, "lane stages must be non-raising"
        comptime assert Self.F.Arg == Scalar[Self.Input]
        comptime if conforms_to(Self.F, _Comparison):
            comptime P = downcast[Self.F, _Comparison]
            comptime assert P.Input == Self.Input and P.Output == Self.Output
            return rebind[SIMD[Self.Output, w]](
                rebind[P](self.stage)(rebind[SIMD[P.Input, w]](x))
            )
        var result = SIMD[Self.Output, w]()
        comptime for i in range(w):
            var value = _unary_shared_as[Never](self.stage, rebind_var[Self.F.Arg](x[i]))
            comptime if Self.F.Out == Bool:
                comptime assert Self.Output == DType.bool
                # A native Bool and a one-lane SIMD mask are distinct in 1.3.
                result[i] = rebind[Scalar[Self.Output]](Int(rebind_var[Bool](value^)).ne(0))
            else:
                comptime assert Self.F.Out == Scalar[Self.Output]
                result[i] = rebind_var[Scalar[Self.Output]](value^)
        return result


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


trait _ScalarFields(DevicePassable, Copyable):
    """Encode only native scalar fields. The operation itself is static."""
    comptime device_type = Self

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        encoder.encode_fields[Self](self, target)


trait _Comparison(_LaneOp, Unary, _ScalarFields):
    """Expose one native mask comparison as a shared scalar stage."""

    @inline(.always)
    def call(self, var arg: Scalar[Self.Input]) -> Bool:
        return Bool(self(arg))

@fieldwise_init
struct AtLeast[dtype: DType](_Comparison):
    """Keep values greater than or equal to the native scalar operand.

    Parameters:
        dtype: The input and threshold dtype.
    """
    comptime Input = Self.dtype
    comptime Arg = Scalar[Self.Input]
    comptime Out = Bool
    comptime Output = DType.bool
    comptime Total = True
    var operand: Scalar[Self.Input]

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest(_as_int(self.operand), Int.max, False))

    @inline(.always)
    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.ge(self.operand)


@fieldwise_init
struct Above[dtype: DType](_Comparison):
    """Keep values strictly greater than the native scalar operand.

    Parameters:
        dtype: The input and threshold dtype.
    """
    comptime Input = Self.dtype
    comptime Arg = Scalar[Self.Input]
    comptime Out = Bool
    comptime Output = DType.bool
    comptime Total = True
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
