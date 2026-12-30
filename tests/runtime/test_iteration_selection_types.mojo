"""Keep source, projected values and exact accumulators independent."""

from std.testing import assert_equal, assert_true
from std.os import abort
from fp.iteration._cpu_selection import _cpu
from fp.iteration._masked import _packed, _scalar
from fp.iteration._properties import _IntFacts
from fp.iteration._queries import _Query, _SelectionStrategy
from fp.iteration._lanes import AtLeast, _Equal, Above, _LaneOp, _Then, _AtWidth, _Maximum, _Minimum
from fp.iteration._selection import _Rule, _matching
from fp.iteration._selection_views import _select
from fp.iteration._views import _map_independent
from fp.iteration._selection_plan import _SelectionPlan
from fp.iteration._sources import _SpanView
from fp.iteration._profile import _IntegerProfile
from fp.iteration._view_facts import _facts
from fp.functions import flow


@fieldwise_init
struct Fraction[total: Bool = False](_LaneOp):
    comptime Input = DType.int32
    comptime Output = DType.float32
    comptime Total = Self.total

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        # A partial projection must never see rejections or tail padding.
        comptime if not Self.total:
            if x.lt(1).reduce_or():
                abort("projected a rejection or padding")
        return x.cast[Self.Output]() / 2


@fieldwise_init
struct Convert[input: DType, output: DType](_LaneOp):
    comptime Input = Self.input
    comptime Output = Self.output
    comptime Total = True

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.cast[Self.Output]()


def check[S: _SelectionStrategy](query: _Query[S], n: Int) raises:
    comptime assert S.Rule.Input == .int32 and S.Rule.Output == .float32
    comptime Item = Scalar[S.Rule.Output]
    var expected = n // 3
    assert_equal(query.count(), expected)
    assert_equal(query.any(), n >= 3)
    assert_equal(query.all(), n == 0)
    var found = query.find()
    assert_equal(Bool(found), n >= 3)
    if found:
        assert_equal(found.value(), Item(1))
    var output = List[Item](length=n + 2, fill=91.5)
    assert_equal(query.compact(output), expected)
    for i in range(expected):
        assert_equal(output[i], rebind[Item](Float32(3 * i + 2) / 2))
    for i in range(expected, len(output)):
        assert_equal(output[i], Item(91.5))
    if n:
        var short = List[Item](length=n - 1, fill=91.5)
        var rejected = False
        try:
            _ = query.compact(short)
        except:
            rejected = True
        assert_true(rejected)
        for x in short:
            assert_equal(x, Item(91.5))


def fractions[w: SIMDLength]() raises:
    var values = List[Int32]()
    for i in range(260):
        values.append(Int32(i if i % 3 == 2 else -i))
    for n in [0, 1, 2, 3, 7, 8, 9, 15, 16, 17, 257]:
        var rule = _Rule(Above(Int32(0)), Fraction())
        var positions = _select(_SpanView(Span(values)[:n]), rule^)
        comptime assert type_of(positions).Element == Optional[Float32]
        check(_packed[w](positions.copy()), n)
        check(_scalar(positions.copy()), n)
        check(_cpu(positions.copy()), n)
        # The same result with speculation permitted exercises automatic
        # packed projection on the AVX2 target, including a mixed tail.
        var total = _Rule(Above(Int32(0)), Fraction[True]())
        check(_cpu(_select(_SpanView(Span(values)[:n]), total^)), n)
        var cursor = positions^._cursor()
        for i in range(n):
            var selected = next(cursor)
            assert_equal(Bool(selected), i % 3 == 2)
            if selected:
                assert_equal(selected.value(), Float32(i) / 2)


def outputs[dtype: DType]() raises:
    # These outputs are selectable even when exact addition rejects their type.
    var values: List[Int32] = [0, -1, 2, 0, 3]
    var rule = _Rule(AtLeast(Int32(0)), Convert[.int32, dtype]())
    var query = _packed[4](_select(_SpanView(Span(values)), rule^))
    var output = List[Scalar[dtype]](length=6, fill=1)
    assert_equal(query.count(), 4)
    assert_equal(query.find(), Optional(Scalar[dtype](0)))
    assert_equal(query.compact(output), 4)
    var expected: List[Int32] = [0, 2, 0, 3, 1, 1]
    for i in range(6):
        assert_equal(output[i], expected[i].cast[dtype]())

    # Complete packs must use the output element width, including Boolean
    # storage. Mixed masks above exercise the individual-store path.
    var all = _Rule(AtLeast(Int32.min), Convert[.int32, dtype]())
    var complete = _packed[4](_select(_SpanView(Span(values)), all^))
    assert_equal(complete.compact(output), len(values))
    for i in range(len(values)):
        assert_equal(output[i], values[i].cast[dtype]())
    assert_equal(output[len(values)], Scalar[dtype](1))


def arithmetic() raises:
    # Signed input no longer determines the exact sum's unsigned output limit.
    var none = _Rule(Above(Int32.max), Convert[.int32, .uint32]())
    var rule = _Rule(AtLeast(Int32(0)), Convert[.int32, .uint32]())
    _ = _SelectionPlan[.total, .int32, .uint32](2147483648, rule, _IntFacts.unknown())
    var rejected = False
    try:
        _ = _SelectionPlan[.total, .int32, .uint32](2147483649, none, _IntFacts.unknown())
    except:
        rejected = True
    assert_true(rejected)
    var values: List[Int32] = [-1, 0, 2, 3]
    var query = _packed[4](_select(_SpanView(Span(values)), rule^))
    var prefix = List[Int64](length=5, fill=91)
    assert_equal(query.total(), Int64(5))
    assert_equal(query.scan(prefix), Int64(5))
    var expected: List[Int64] = [0, 0, 2, 5, 91]
    assert_equal(prefix, expected)


def proof_fallback() raises:
    # An unsupported intermediate integer proof must retain an execution path.
    var predicate = _Then(Convert[.int32, .float32](), Convert[.float32, .int32]())
    var test = _Then(predicate^, Above(Int32(1)))
    var rule = _Rule(test^, Fraction())
    var query = _cpu(_select(_IntegerProfile[.int32]([0, 1, 2, 3]), rule^))
    assert_equal(query.count(), 2)
    assert_equal(query.find(), Optional(Float32(1)))


def membership[dtype: DType]() raises:
    # No integer proof or additive operation is required to select lanes.
    comptime Item = Scalar[dtype]
    var values = List[Item](length=259, fill=0)
    values[1] = 4
    values[258] = 7
    var positions = _select(_SpanView(Span(values)), _matching(Above(Item(2))))
    var query = _cpu(positions.copy())
    assert_equal(query.count(), 2)
    assert_equal(query.find(), Optional(Item(4)))
    assert_true(query.any() and not query.all())
    var output = List[Item](length=len(values), fill=9)
    assert_equal(query.compact(output), 2)
    assert_equal(output[0], Item(4))
    assert_equal(output[1], Item(7))
    assert_equal(output[2], Item(9))
    assert_equal(_packed[4](positions.copy()).count(), 2)
    assert_equal(_scalar(positions^).count(), 2)


def comparison_edges() raises:
    var nan = Float64(0) / Float64(0)
    var floats = List[Float64](length=1027, fill=nan)
    floats[5] = -0.0
    floats[1026] = 0.0
    var source = _SpanView(Span(floats))
    assert_equal(_cpu(_select(source.copy(), _matching(_Equal(nan)))).count(), 0)
    var zeros = _cpu(_select(source^, _matching(_Equal(Float64(0)))))
    assert_equal(zeros.count(), 2)
    var first = zeros.find().value()
    assert_true(Float64(1) / first < 0)

    var wide = List[UInt64](length=1027, fill=UInt64.max)
    wide[0] = 0
    wide[1026] = UInt64(Int.max)
    var high = _matching(Above(UInt64(Int.max)))
    var matches = _cpu(_select(_SpanView(Span(wide)), high^))
    assert_equal(matches.count(), 1025)
    assert_equal(matches.find(), Optional(UInt64.max))


def composed_map[w: SIMDLength]() raises:
    # The same operation supports fixed-width stages, independent positions
    # and guarded selection without giving a general Unary speculative reads.
    var project = _Then(Convert[.int32, .float32](), _Minimum(Float32(3)))
    var values: List[Int32] = [-1, 0, 2, 7]
    var mapped = _map_independent(_SpanView(Span(values)), _AtWidth(project.copy()))
    var selected = _select(_SpanView(Span(values)), _Rule(Above(Int32(0)), project.copy()))
    var expected: List[Float32] = [-1, 0, 2, 3]
    for i in range(len(values)):
        assert_equal(mapped[i], expected[i])
        if values[i] > 0:
            assert_equal(selected[i], Optional(expected[i]))
        else:
            assert_true(not selected[i])

    var fixed = _AtWidth[type_of(project), w](project^)
    var floor = _Maximum(Float32(1))
    var chain = flow(fixed^, _AtWidth[type_of(floor), w](floor^))
    assert_equal(chain(SIMD[.int32, w](-2)), SIMD[.float32, w](1))
    assert_equal(chain(SIMD[.int32, w](7)), SIMD[.float32, w](3))

    # Integer reasoning must stop even when the final type is integral.
    var restored = _map_independent(mapped^, _AtWidth(Convert[.float32, .int32]()))
    var facts = _facts(restored)
    assert_equal(facts.lower, Int.min)
    assert_equal(facts.upper, Int.max)
    assert_equal(restored[3], Int32(3))

    var wide: List[UInt64] = [UInt64.max, 0]
    var high = _map_independent(_SpanView(Span(wide)), _AtWidth(_Maximum(UInt64(Int.max))))
    assert_equal(high[0], UInt64.max)
    assert_equal(high[1], UInt64(Int.max))


def main() raises:
    composed_map[1]()
    composed_map[4]()
    comparison_edges()
    membership[.float32]()
    membership[.float64]()
    membership[.uint64]()
    membership[.int]()
    fractions[1]()
    fractions[4]()
    fractions[8]()
    outputs[.bool]()
    outputs[.int64]()
    outputs[.uint64]()
    arithmetic()
    proof_fallback()
