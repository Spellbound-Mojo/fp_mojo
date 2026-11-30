"""Iterative `Node` destruction across repeated-child DAGs, aliases, and heap payloads."""
from std.testing import assert_equal, assert_true
from fp.adt import Data, Cases, Node, Value


struct DagDropPayload(Movable, Deinitable):
    """Non-copyable payload owning heap data and counting every destruction."""

    var tag: Int
    var text: String
    var nums: List[Int]
    var drops: Pointer[Int, MutUntrackedOrigin]

    def __init__(out self, tag: Int, drops: Pointer[Int, MutUntrackedOrigin]):
        self.tag = tag
        self.text = String("node-", tag)
        self.nums = [tag, tag + 1]
        self.drops = drops

    def __deinit__(deinit self):
        if len(self.nums) == 2 and self.nums[0] == self.tag and self.text == String("node-", self.tag):
            self.drops[] += 1


@fieldwise_init
struct DagLeaf(Movable):
    var payload: DagDropPayload


@fieldwise_init
struct DagAdd[R: Value](Movable):
    var left: Self.R
    var right: Self.R
    var payload: DagDropPayload


@fieldwise_init
struct DagSeq[R: Value](Movable):
    var items: List[Self.R]
    var payload: DagDropPayload


@fieldwise_init
struct DagMix[R: Value](Movable):
    var direct: Self.R
    var maybe: Optional[Self.R]
    var payload: DagDropPayload


struct DagData(Data):
    comptime Layer[R: Value] = Cases[DagLeaf, DagAdd[R], DagSeq[R], DagMix[R]]


comptime DNode = Node[DagData]


def test_deep_repeated_binary_dag() raises:
    var drops = 0
    var ptr = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime depth = 100_000
    var cur: DNode = DagLeaf(DagDropPayload(0, ptr))
    for i in range(1, depth + 1):
        cur = DagAdd(cur, cur, DagDropPayload(i, ptr))
    assert_equal(drops, 0)
    _ = cur^
    assert_equal(drops, depth + 1)


def test_deep_repeated_list_dag() raises:
    var drops = 0
    var ptr = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime depth = 50_000
    var cur: DNode = DagLeaf(DagDropPayload(0, ptr))
    for i in range(1, depth + 1):
        cur = DagSeq([cur, cur, cur], DagDropPayload(i, ptr))
    _ = cur^
    assert_equal(drops, depth + 1)


def test_deep_mixed_optional_dag() raises:
    var drops = 0
    var ptr = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    comptime depth = 50_000
    var cur: DNode = DagLeaf(DagDropPayload(0, ptr))
    for i in range(1, depth + 1):
        cur = DagMix(cur, Optional(cur), DagDropPayload(i, ptr))
    _ = cur^
    assert_equal(drops, depth + 1)


def test_surviving_alias_and_shared_fast_path() raises:
    var drops = 0
    var ptr = Pointer(to=drops).unsafe_origin_cast[MutUntrackedOrigin]()
    var shared: DNode = DagLeaf(DagDropPayload(1, ptr))
    var mid: DNode = DagAdd(shared, shared, DagDropPayload(2, ptr))
    var root: DNode = DagAdd(mid, mid, DagDropPayload(3, ptr))
    assert_true(shared.shared())
    assert_true(mid.shared())
    _ = root^
    # `mid` and `shared` survive because local aliases remain live.
    assert_equal(drops, 1)
    _ = mid^
    assert_equal(drops, 2)
    assert_true(not shared.shared())
    _ = shared^
    assert_equal(drops, 3)


def main() raises:
    test_deep_repeated_binary_dag()
    test_deep_repeated_list_dag()
    test_deep_mixed_optional_dag()
    test_surviving_alias_and_shared_fast_path()
