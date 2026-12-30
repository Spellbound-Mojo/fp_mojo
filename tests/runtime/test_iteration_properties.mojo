"""Dropping any proven fact can change cost but must preserve the result."""

from std.iter import next
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true
from fp.algebra.monoids import IntSumMonoid
from fp.iteration import run_lengths
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._advance import _remaining_count
from fp.iteration._masked import _scalar
from fp.iteration._cpu_selection import _cpu
from fp.iteration._count_policy import _preferred_count_method
from fp.iteration._count_plan import _CountChoices
from fp.iteration._selection_plan import _Membership
from fp.iteration._lanes import (
    AtLeast, _AtMost, _BitAnd, _Equal, Above, _Keep, _LaneOp, _Less, _Maximum, _Minimum, _Then,
    _Unequal, _AtWidth,
)
from fp.iteration._selection import _Rule, _matching
from fp.iteration._views import (
    _map_independent, _MapView, _Stride, _ZipView, _gather, _gather_view, _remaining_view, _repeat,
    _reverse, _slice,
)
from fp.iteration._selection_views import _select
from fp.iteration._properties import _FactInteger, _HasIntFacts, _IntFacts, _IntTest, _Order
from fp.iteration._indexed_count import _indexed_count
from fp.iteration._count_equal import _count_equal
from fp.iteration._view_terminals import _indexed_combine
from fp.iteration._profile import _IntegerProfile
from fp.iteration._view_facts import _facts, _int_at


@fieldwise_init
struct Measured[V: _IndexedView](_IndexedView, _HasIntFacts):
    # Only test instrumentation can erase facts independently. No new promises.
    comptime Element = Self.V.Element
    var source: Self.V
    var reads: ArcPointer[Int]
    var keep_order: Bool
    var keep_unique: Bool
    var keep_bounds: Bool

    def __len__(self) -> Int:
        return len(self.source)

    def _int_facts(self) -> _IntFacts:
        var proof = _facts(self.source)
        if not self.keep_order:
            proof.order = _Order.unknown
        if not self.keep_unique:
            proof.unique = False
        if not self.keep_bounds:
            proof.lower = Int.min
            proof.upper = Int.max
        return proof^

    def _read(self, i: Int) -> Self.Element:
        self.reads[] += 1
        return self.source._read(i)


def verify_view[V: _IndexedView](var view: V, items: List[Int]) raises:
    comptime assert _FactInteger[V.Element]
    var plain = _SpanView(Span(items))
    var reads = ArcPointer(0)
    var observed = Measured(view^, reads.copy(), True, True, True)
    var proof = _facts(observed)
    assert_equal(reads[], 0)
    for i in range(len(items)):
        assert_equal(_int_at(observed, i), items[i])
        assert_true(proof.lower <= items[i] <= proof.upper)
        if i:
            if proof.order == .ascending:
                assert_true(items[i - 1] <= items[i])
            if proof.order == .descending:
                assert_true(items[i - 1] >= items[i])
        if proof.unique:
            for j in range(i):
                assert_true(items[j] != items[i])
    for key in range(-2, 3):
        var expected = 0
        for x in items:
            expected += Int(x == key)
        assert_equal(_count_equal(plain, key), expected)
        for mask in range(8):
            observed.keep_order = Bool(mask & 1)
            observed.keep_unique = Bool(mask & 2)
            observed.keep_bounds = Bool(mask & 4)
            assert_equal(_count_equal(observed, key), expected)


def verify(items: List[Int]) raises:
    verify_view(_IntegerProfile[.int](items.copy()), items)
    # An independent reference for a reversed, saturated projection and
    # a nonmonotone one. Erase every subset of the derived facts.
    var narrow = List[Int16]()
    var clipped = List[Int]()
    var bits = List[Int]()
    for x in items:
        narrow.append(Int16(x))
        bits.append(x & 1)
    for i in range(len(items)):
        clipped.append(max(0, min(1, items[len(items) - 1 - i])))
    var reverse = _reverse(_IntegerProfile[.int16](narrow^))
    var clamp = _Then(_Maximum(Int16(0)), _Minimum(Int16(1)))
    verify_view(_map_independent(reverse^, _AtWidth(clamp^)), clipped)
    verify_view(_map_independent(_IntegerProfile[.int](items.copy()), _AtWidth(_BitAnd(Int(1)))), bits)


def counters() raises:
    var reads = ArcPointer(0)
    var v = Measured(_Stride(0, 1024, 1), reads.copy(), True, True, True)
    assert_equal(_count_equal(v, -1), 0)
    assert_equal(reads[], 0)

    # An eligible search is not necessarily preferred. Neither its admission
    # nor its estimated preference may inspect the source, and declining the
    # indexed executor must also leave every read to the caller's fallback.
    var tiny = Measured(_Stride(0, 7, 1), reads.copy(), True, False, False)
    var plan = _Membership(len(tiny), _facts(tiny), Optional(_IntTest.equal(3)))
    var choices = _CountChoices(plan, True)
    assert_true(choices.allows(.ordered))
    assert_true(not choices.allows(.unique))
    assert_true(_preferred_count_method(choices, len(tiny)) == .linear)
    assert_true(not _indexed_count(tiny, plan, .linear))
    assert_equal(reads[], 0)
    assert_equal(_indexed_count(tiny, plan, .ordered).value(), 1)
    assert_true(reads[] > 0)
    reads[] = 0
    assert_equal(_count_equal(tiny, 3), 1)
    assert_equal(reads[], 7)
    reads[] = 0
    tiny.keep_unique = True
    plan.facts = _facts(tiny)
    choices = _CountChoices(plan, True)
    assert_true(choices.allows(.ordered) and choices.allows(.unique))
    assert_true(_preferred_count_method(choices, len(tiny)) == .unique)
    assert_equal(reads[], 0)
    assert_equal(_count_equal(tiny, 3), 1)
    assert_equal(reads[], 4)
    plan.test = Optional(_IntTest(3, 3, True))
    reads[] = 0
    assert_equal(_indexed_count(tiny, plan, .unique).value(), 6)
    assert_equal(reads[], 4)
    choices = _CountChoices(plan, False)
    assert_true(not choices.allows(.ordered) and not choices.allows(.unique))
    assert_true(_preferred_count_method(choices, 1024) == .linear)
    plan.test = None
    choices = _CountChoices(plan, True)
    assert_true(not choices.allows(.ordered) and not choices.allows(.unique))
    assert_true(_preferred_count_method(choices, 1024) == .linear)
    reads[] = 0
    v.keep_bounds = False
    assert_equal(_count_equal(v, -1), 0)
    assert_true(0 < reads[] < 20)
    reads[] = 0
    assert_equal(_count_equal(v, 500), 1)
    var first = reads[]
    v.keep_unique = False
    reads[] = 0
    assert_equal(_count_equal(v, 500), 1)
    assert_true(first < reads[] < 30)
    v.keep_order = False
    reads[] = 0
    assert_equal(_count_equal(v, 500), 1)
    assert_equal(reads[], 1024)
    v.keep_unique = True
    reads[] = 0
    assert_equal(_count_equal(v, 500), 1)
    assert_equal(reads[], 501)

    var constant = Measured(_Stride(8, 10, 0), reads.copy(), True, True, True)
    reads[] = 0
    assert_equal(_count_equal(constant, 8), 10)
    assert_equal(reads[], 0)


def equivalent_counts() raises:
    # Erase each guarantee independently. Both spellings must use the
    # same evidence even if the selection projects every hit to zero.
    for copies in [1, 4]:
        var values = List[Int32]()
        for i in range(1024):
            values.append(Int32(i // copies))
        for mask in range(8):
            var ordered = Bool(mask & 1)
            var unique = Bool(mask & 2) and copies == 1
            var bounded = Bool(mask & 4)
            for key in [-1, 50, 1024]:
                var reads = ArcPointer(0)
                var measured = Measured(
                    _IntegerProfile[.int32](values.copy()), reads.copy(), ordered, unique, bounded
                )
                var expected = copies if key == 50 else 0
                assert_equal(_count_equal(measured, key), expected)
                var direct = reads[]
                if bounded and (expected == 0 or unique):
                    assert_equal(direct, 0)
                elif ordered:
                    assert_true(0 < direct <= 23)
                elif unique and expected:
                    assert_equal(direct, 51)
                else:
                    assert_equal(direct, len(values))
                reads[] = 0
                var rule = _Rule(_Equal(Int32(key)), _Minimum(Int32(0)))
                var query = _scalar(_select(measured^, rule^))
                assert_equal(query.count(), expected)
                assert_equal(reads[], direct)
                reads[] = 0
                var automatic = _cpu(query^._into_positions())
                assert_equal(automatic.count(), expected)
                assert_equal(reads[], direct)


@fieldwise_init
struct Between(_LaneOp):
    # A new predicate can supply both edges without changing the planner.
    comptime Total = True
    comptime Input = DType.int32
    comptime Output = DType.bool
    var low: Int32
    var high: Int32

    def _test(self, source: _IntFacts) -> Optional[_IntTest]:
        return Optional(_IntTest(Int(self.low), Int(self.high), False))

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.ge(self.low) & x.le(self.high)


def comparison[P: _LaneOp](
    values: List[Int32], predicate: P, max_reads: Int, min_reads: Int = 0
) raises where (
    P.Input == DType.int32 and P.Output == DType.bool and Scalar[P.Input] == Int32
):
    # The reference executes the original operations on every input.
    var expected = 0
    for x in values:
        expected += Int(predicate(rebind[Scalar[P.Input]](x)))
    var rule = _matching(predicate.copy())
    comptime dtype = type_of(rule).dtype
    var items = rebind[List[Scalar[dtype]]](values).copy()
    var reads = ArcPointer(0)
    var measured = Measured(
        _IntegerProfile[dtype](items^), reads.copy(), True, True, True
    )
    var query = _scalar(_select(measured^, rule^))
    assert_equal(query.count(), expected)
    assert_true(min_reads <= reads[] <= max_reads)


def comparisons() raises:
    for direction in [-1, 1]:
        var inputs = List[Int32]()
        for i in range(257):
            inputs.append(Int32(direction * (i // 4 - 32)))
        # Nine probes per edge, plus at most one equality check.
        for key in [Int32.min, -32, -7, 0, 7, 32, Int32.max]:
            comparison(inputs, _Less(key), 9)
            comparison(inputs, _AtMost(key), 9)
            comparison(inputs, Above(key), 9)
            comparison(inputs, AtLeast(key), 9)
            comparison(inputs, _Equal(key), 19)
            comparison(inputs, _Unequal(key), 19)
            var floor = _Maximum(Int32(-7))
            var cap = _Minimum(Int32(7))
            var clamp = _Then(floor.copy(), cap.copy())
            var left = _Then(clamp.copy(), _Equal(key))
            var right = _Then(floor^, _Then(cap^, _Equal(key)))
            var limit = 0 if key < -7 or key > 7 else (9 if key == -7 or key == 7 else 19)
            comparison(inputs, left, limit)
            comparison(inputs, right, limit)
            comparison(inputs, _Then(clamp^, _Unequal(key)), limit)
        comparison(inputs, Between(-2, 5), 18, 1)
        comparison(inputs, _Then(_Minimum(Int32(5)), Between(-2, 5)), 9, 1)
        comparison(inputs, _Then(_Maximum(Int32(6)), Between(-2, 5)), 0)
        # The mask can prove an empty result. Its nonuniform hits need
        # a real pass because they need not form a contiguous interval.
        comparison(inputs, _Then(_BitAnd(Int32(3)), _Equal(Int32(4))), 0)
        comparison(inputs, _Then(_BitAnd(Int32(3)), _Equal(Int32(2))), len(inputs), len(inputs))


def parity(var x: Int) -> Int:
    return x & 1


def difference(var x: Int, var y: Int) -> Int:
    return x - y


def transforms() raises:
    var v = _reverse(_slice(_Stride(-10, 41, 1), 2, 41, 3))
    assert_true(_facts(v).order == .descending and _facts(v).unique)
    var cursor = v^._cursor()
    assert_equal(next(cursor), 28)
    var tail = _remaining_view(cursor^)
    assert_true(_facts(tail).order == .descending and _facts(tail).unique)
    assert_equal(_count_equal(tail, 28), 0)
    var repeated = _repeat[True](tail^, 3)
    assert_true(_facts(repeated).order == .descending and not _facts(repeated).unique)
    assert_equal(_count_equal(repeated, 16), 3)
    var cycle = _repeat[False](_reverse(repeated^), 2)
    assert_true(_facts(cycle).order == .unknown and not _facts(cycle).unique)
    assert_equal(_count_equal(cycle, 16), 6)
    assert_equal(_count_equal(_repeat[True](_Stride(0, 5, 1), 0), 0), 0)
    assert_equal(_count_equal(_repeat[False](_Stride(0, 0, 1), 5), 0), 0)
    var mapped = _MapView[_Stride, Int, parity](_Stride(10, 8, 1))
    var zipped = _ZipView[_Stride, _Stride, Int, difference](_Stride(4, 8, 1), _Stride(4, 6, 1))
    assert_equal(_count_equal(mapped, 1), 4)
    assert_equal(_count_equal(zipped, 0), 6)
    assert_true(_facts(mapped).order == .unknown and not _facts(zipped).unique)


def gathers() raises:
    var ids: List[Int] = [4, 3, 3, 0]
    var reads = ArcPointer(0)
    for keep in range(2):
        reads[] = 0
        var positions = Measured(_IntegerProfile[.int](ids.copy()), reads.copy(), True, True, Bool(keep))
        var v = _gather_view(_Stride(10, 5, -2), positions^)
        assert_equal(reads[], 0 if keep else len(ids))
        assert_true(_facts(v).order == .ascending and not _facts(v).unique)
        assert_equal(_count_equal(v, 4), 2)
        assert_equal(_count_equal(v, 10), 1)
    var raw = _gather(_Stride(10, 5, -2), Span(ids))
    assert_true(_facts(raw).order == .unknown and not _facts(raw).unique)
    assert_equal(_count_equal(raw, 4), 2)
    # Unit spacing makes the narrowed bounds exact here.
    var loose = _slice(_Stride(-1, 7, 1), 1, 6)
    assert_equal(_facts(loose).lower, 0)
    assert_equal(_facts(loose).upper, 4)
    var ok = _gather_view(_Stride(8, 5, 1), loose^)
    assert_equal(_count_equal(ok, 12), 1)
    # Wider spacing can leave loose bounds. Validate the three real
    # positions [0, 2, 4] before trusting them, even though all are valid.
    reads[] = 0
    var wider = _slice(_Stride(-2, 5, 2), 1, 4)
    assert_true(_facts(wider).lower < 0 and _facts(wider).upper >= 5)
    var observed = Measured(wider^, reads.copy(), True, True, True)
    var checked = _gather_view(_Stride(8, 5, 1), observed^)
    assert_equal(reads[], 3)
    assert_equal(_count_equal(checked, 10), 1)
    for bad in range(2):
        var rejected = False
        try:
            _ = _gather_view(_Stride(0, 5, 1), _Stride(bad - 1, 6, 1))
        except:
            rejected = True
        assert_true(rejected)


def extremes() raises:
    var edges: List[Int] = [Int.min, Int.min, -2, 0, Int.max, Int.max]
    var down = _reverse(_IntegerProfile[.int](edges^))
    assert_equal(_count_equal(down, Int.min), 2)
    assert_equal(_count_equal(down, Int.max), 2)
    assert_equal(_count_equal(down, 1), 0)
    # Exercise both sentinel-free search directions beyond the linear cutoff.
    for direction in [-1, 1]:
        var endpoints = List[Int]()
        for i in range(32):
            var j = i if direction == 1 else 31 - i
            endpoints.append(Int.min if j < 3 else (Int.max if j >= 27 else j))
        var large = _IntegerProfile[.int](endpoints^)
        assert_equal(_count_equal(large, Int.min), 3)
        assert_equal(_count_equal(large, Int.max), 5)
    assert_equal(_count_equal(_Stride(0, 2, Int.min), Int.min), 1)
    assert_equal(_count_equal(_Stride(0, Int.max, 1), Int.max - 1), 1)
    assert_equal(_count_equal(_Stride(1, Int.max, 0), 1), Int.max)
    assert_true(_facts(_Stride(Int.max, 2, 1)).order == .unknown)
    assert_true(_facts(_Stride(Int.min, 2, -1)).order == .unknown)
    assert_true(_facts(_Stride(0, 3, Int.max)).order == .unknown)


def storage() raises:
    var items: List[Int] = [1, 2, 3]
    var profile = _IntegerProfile[.int](items.copy())
    items[1] = 0
    assert_equal(_count_equal(profile, 0), 0)
    assert_equal(_count_equal(profile, 2), 1)
    assert_equal(_count_equal(_SpanView(Span(items)), 0), 1)


def composed_suffix() raises:
    var values = _IntegerProfile[.int]([10, 20, 20, 30])
    var positions = _repeat[True](_Stride(0, 4, 1), 2)
    var cursor = _reverse(_gather_view(values^, positions^))._cursor()
    assert_equal(next(cursor), 30)
    assert_equal(_remaining_count(cursor), Optional(7))
    var tail = _remaining_view(cursor^)
    assert_equal(_count_equal(tail, 20), 4)
    assert_equal(_indexed_combine[IntSumMonoid](tail), 130)
    var runs = run_lengths(tail^._cursor())
    assert_equal(next(runs), (30, 1))
    assert_equal(next(runs), (20, 4))
    assert_equal(next(runs), (10, 2))
    assert_equal(_remaining_count(runs), Optional(0))


def membership[P: _LaneOp](predicate: P, expected: Int) raises where (
    P.Input == DType.int32 and P.Output == DType.bool and Scalar[P.Input] == Int32
):
    var reads = ArcPointer(0)
    var rule = _Rule(predicate.copy(), _Minimum(Int32(0)))
    comptime dtype = type_of(rule).dtype
    var items: List[Scalar[dtype]] = [-3, 0, 4, 4, 9]
    for keep in range(2):
        reads[] = 0
        var source = Measured(
            _IntegerProfile[dtype](items.copy()), reads.copy(), True, True, Bool(keep)
        )
        var query = _scalar(_select(source^, rule.copy()))
        assert_equal(query.count(), expected)
        var decided = Bool(keep) and (expected == 0 or expected == len(items))
        assert_equal(reads[], 0 if decided else len(items))
        assert_equal(query.any(), expected > 0)
        assert_equal(query.all(), expected == len(items))
        if decided:
            assert_equal(reads[], 0)


@fieldwise_init
struct ToFloat(_LaneOp):
    comptime Input = DType.int32
    comptime Output = DType.float32
    comptime Total = True

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return x.cast[DType.float32]()


def decisions() raises:
    membership(_Less(Int32(-3)), 0)
    membership(_Less(Int32(4)), 2)
    membership(_AtMost(Int32(9)), 5)
    membership(Above(Int32(9)), 0)
    membership(AtLeast(Int32(-3)), 5)
    membership(_Equal(Int32(10)), 0)
    membership(_Equal(Int32(4)), 2)
    membership(_Unequal(Int32(10)), 5)
    membership(_Unequal(Int32(4)), 3)
    membership(_Then(_Maximum(Int32(1)), _Less(Int32(10))), 5)
    # Float intermediates lose integer evidence but remain executable.
    var floating = _Then(ToFloat(), _Less(Float32(10)))
    var reads = ArcPointer(0)
    var src = Measured(_IntegerProfile[.int32]([1, 2, 3]), reads.copy(), True, True, True)
    var filtered = _scalar(_select(src^, _Rule(floating^, _Keep[.int32]())))
    assert_equal(filtered.count(), 3)
    assert_equal(reads[], 3)
    var empty = _IntegerProfile[.int32]([])
    var rule = _Rule(_Less(Int32(1)), _Keep[.int32]())
    var query = _scalar(_select(empty^, rule^))
    assert_equal(query.count(), 0)
    assert_true(not query.any() and query.all() and not query.find())
    # A proven empty selection can answer each query without touching the
    # source. Output size and exact arithmetic checks still run first.
    var observed_reads = ArcPointer(0)
    var known = Measured(
        _IntegerProfile[.int32]([2, 3, 4]), observed_reads.copy(), True, True, True
    )
    var empty_rule = _Rule(_Less(Int32(0)), _Keep[.int32]())
    var known_empty = _scalar(_select(known^, empty_rule^))
    assert_true(not known_empty.find())
    assert_equal(known_empty.total(), Int64(0))
    var prefixes: List[Int64] = [91, 91, 91, 91]
    var packed: List[Int32] = [92, 92, 92, 92]
    assert_equal(known_empty.scan(prefixes), Int64(0))
    assert_equal(known_empty.compact(packed), 0)
    assert_equal(prefixes, [0, 0, 0, 91])
    assert_equal(packed, [92, 92, 92, 92])
    assert_equal(observed_reads[], 0)
    var short: List[Int64] = [91]
    var rejected = False
    try:
        _ = known_empty.scan(short)
    except e:
        assert_equal(String(e), "masked output needs space for every input")
        rejected = True
    assert_true(rejected)
    assert_equal(short, [91])
    assert_equal(observed_reads[], 0)


def tighter_bounds() raises:
    # Unique integer values need not be consecutive. Narrow only by the
    # minimum distance proved by the number of omitted positions.
    var values = _IntegerProfile[.int]([0, 5, 9, 12, 21])
    var middle = _slice(_reverse(values^), 1, 3)
    var proof = _facts(middle)
    assert_true(proof.order == .descending and proof.unique)
    assert_equal(proof.lower, 2)
    assert_equal(proof.upper, 20)
    assert_equal(_count_equal(middle, 12), 1)
    var ids = _IntegerProfile[.int]([3, 3, 1])
    var selection = _gather_view(_Stride(10, 5, 1), ids^)
    var derived = _facts(selection)
    assert_true(derived.order == .descending and not derived.unique)
    assert_equal(derived.lower, 11)
    assert_equal(derived.upper, 13)
    assert_equal(_count_equal(selection, 13), 2)
    var repeated = _slice(_IntegerProfile[.int]([1, 1, 2, 2]), 1, 3)
    assert_equal(_facts(repeated).lower, 1)
    assert_equal(_facts(repeated).upper, 2)
    var ends = _slice(_IntegerProfile[.int]([Int.min, -1, Int.max]), 1, 2)
    assert_equal(_facts(ends).lower, Int.min + 1)
    assert_equal(_facts(ends).upper, Int.max - 1)
    # Tightening can reach, but must never step past, either Int endpoint.
    var high = _slice(_Stride(Int.max - 2, 3, 1), 2, 3)
    var low = _slice(_Stride(Int.min + 2, 3, -1), 2, 3)
    assert_equal(_facts(high).lower, Int.max)
    assert_equal(_facts(low).upper, Int.min)
    assert_equal(_count_equal(high, Int.max), 1)
    assert_equal(_count_equal(low, Int.min), 1)
    var wrapped = _slice(_Stride(Int.max, 2, 1), 0, 1)
    assert_true(_facts(wrapped).order == .unknown)
    assert_equal(_facts(wrapped).lower, Int.min)


def projected() raises:
    var numbers: List[UInt32] = [0, 2147483648, 4294967295]
    var base = _IntegerProfile[.uint32](numbers.copy())
    var increasing = _map_independent(base^, _AtWidth(_Minimum(UInt32(4294967295))))
    assert_true(_facts(increasing).unique)
    assert_equal(_facts(increasing).upper, 4294967295)
    assert_equal(_count_equal(increasing, 4294967295), 1)
    assert_equal(_count_equal(increasing, -1), 0)
    var collisions = _map_independent(increasing^, _AtWidth(_Minimum(UInt32(2147483648))))
    assert_true(not _facts(collisions).unique)
    assert_equal(_count_equal(collisions, 2147483648), 2)
    var signed = _map_independent(_IntegerProfile[.int8]([-128, 0, 127]), _AtWidth(_Maximum(Int8(-5))))
    assert_equal(_count_equal(signed, -5), 1)
    var u8 = _map_independent(_IntegerProfile[.uint8]([0, 255]), _AtWidth(_BitAnd(UInt8(127))))
    assert_equal(_count_equal(u8, 127), 1)
    var u16 = _map_independent(_IntegerProfile[.uint16]([65535, 0]), _AtWidth(_Keep[.uint16]()))
    assert_equal(_count_equal(u16, 65535), 1)
    assert_true(_facts(u16).order == .descending and _facts(u16).unique)
    var reads = ArcPointer(0)
    var source = Measured(_Stride(-100, 201, 1), reads.copy(), True, True, True)
    var constant = _map_independent(source^, _AtWidth(_Then(_Minimum(Int(2)), _Maximum(Int(5)))))
    assert_equal(_count_equal(constant, 5), 201)
    assert_equal(_count_equal(constant, 2), 0)
    assert_equal(reads[], 0)

    # Bounds of clamped indices are independent of mutable input values.
    var ids: List[Int] = [0, 9, -3]
    var measured = Measured(_SpanView(Span(ids)), reads.copy(), True, True, True)
    var positions = _map_independent(measured^, _AtWidth(_Then(_Maximum(Int(0)), _Minimum(Int(2)))))
    var gathered = _gather_view(_Stride(5, 3, 1), positions^)
    assert_equal(reads[], 0)
    assert_equal(gathered[1], 7)
    ids[1] = 1
    assert_equal(gathered[1], 6)
    assert_equal(_count_equal(gathered, 5), 2)
    var mutable = _map_independent(_SpanView(Span(ids)), _AtWidth(_Keep[DType.int]()))
    ids[0] = Int.max
    assert_equal(_count_equal(mutable, Int.max), 1)


def dense_domain() raises:
    # The interval is complete even when no ordering fact is present.
    for lo in [Int.min, -2, Int.max - 4]:
        var hi = lo + 4
        for negated in [False, True]:
            var test = _IntTest(lo + 1, hi - 1, negated)
            var facts = _IntFacts(.unknown, True, lo, hi)
            var plan = _Membership(5, facts^, Optional(test^))
            assert_equal(plan.count().value(), 2 if negated else 3)
            # Losing either coverage or uniqueness invalidates the proof.
            plan.length = 4
            assert_true(not plan.count())
            plan.length = 5
            plan.facts.unique = False
            assert_true(not plan.count())
    var reads = ArcPointer(0)
    var source = Measured(_Stride(0, 33, 1), reads.copy(), False, True, True)
    assert_equal(_count_equal(source, 18), 1)
    assert_equal(reads[], 0)
    source.keep_unique = False
    assert_equal(_count_equal(source, 18), 1)
    assert_equal(reads[], 33)


def main() raises:
    # The proof domain is narrower than the set of executable scalar types.
    comptime assert _FactInteger[Int]
    comptime assert _FactInteger[Int8] and _FactInteger[UInt8]
    comptime assert _FactInteger[Int16] and _FactInteger[UInt16]
    comptime assert _FactInteger[Int32] and _FactInteger[UInt32]
    comptime assert not _FactInteger[Int64] and not _FactInteger[UInt64]
    comptime assert not _FactInteger[Float32] and not _FactInteger[Bool]
    comptime assert not _FactInteger[SIMD[.int16, 4]] and not _FactInteger[String]
    dense_domain()
    equivalent_counts()
    comparisons()
    tighter_bounds()
    projected()
    decisions()
    composed_suffix()
    var cases = 1
    for n in range(7):
        for encoding in range(cases):
            var bits = encoding
            var items = List[Int]()
            for _ in range(n):
                items.append(bits % 3 - 1)
                bits //= 3
            verify(items)
        cases *= 3
    counters()
    transforms()
    gathers()
    extremes()
    storage()
