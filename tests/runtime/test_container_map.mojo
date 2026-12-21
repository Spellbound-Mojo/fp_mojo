"""Pipeline.map preserves native shape, evaluation, ownership and exact errors."""
from std.collections import Array, Deque, LinkedList, StringDict
from std.hash import DefaultHashBuilder, DefaultComptimeHasher, Hasher, HasherBuilder
from fp._internal.native_collections import _empty_dict_like
from std.memory import ArcPointer
from std.testing import assert_equal
from fp.functions import pipeline, pipeline_values, Pipeline
from fp.iteration import iterated, collect_list
from fp.callables import as_unary, MutableUnary, OnceUnary
from fp.algebra import ListFamily, OptionalFamily
from fp.data import Result, Ok, Err
from test_algebra_third_party import Cell, CellFamily


def container_text(value: Int) -> String: return String(value)
def container_square(value: Int) -> Int: return value * value

@fieldwise_init
struct ContainerMapFailure(Movable):
    var at: Int

@fieldwise_init
struct ContainerMapItem(Movable):
    var value: Int
    var drops: ArcPointer[Int]
    def __deinit__(deinit self):
        self.drops[] += 1

@fieldwise_init
struct ContainerMapCounter(MutableUnary):
    comptime Arg = Int
    comptime Out = Int
    var calls: Int
    def call_mut(mut self, var arg: Int) -> Int:
        self.calls += 1
        return arg + self.calls

@fieldwise_init
struct ContainerMapOnce(OnceUnary):
    comptime Arg = Int
    comptime Out = Int
    def call_once(deinit self, var arg: Int) -> Int:
        return arg + 1


@fieldwise_init
struct ContainerMapKey(Movable, Hashable, Equatable):
    var value: Int
    var drops: ArcPointer[Int]
    def __deinit__(deinit self):
        self.drops[] += 1
    def __hash__[H: Hasher](self, mut hasher: H):
        self.value.__hash__(hasher)
    def __eq__(self, other: Self) -> Bool:
        return self.value == other.value


def container_checked(var value: ContainerMapItem) raises ContainerMapFailure -> ContainerMapItem:
    if value.value == 2:
        raise ContainerMapFailure(value.value)
    return ContainerMapItem(value.value * 2, value.drops)


def container_generic[T: Movable & Deinitable, U: Movable & Deinitable, //,
                      F: def(var T) -> U](ref function: F, var values: List[T]) -> List[U]:
    return pipeline[ListFamily](values^).map(function).get()


def container_generic_raised[T: Movable & Deinitable, U: Movable & Deinitable,
                            E: Movable & Deinitable, //, F: def(var T) raises E -> U](
    ref function: F, var values: List[T]
) raises E -> List[U]:
    return pipeline[ListFamily](values^).raising[E]().map(function).get()


struct ContainerHashState(HasherBuilder, Copyable, Defaultable):
    comptime Hasher = DefaultComptimeHasher
    var seed: Int

    def __init__(out self, seed: Int = 0):
        self.seed = seed

    def build_hasher(self) -> Self.Hasher:
        var hasher = Self.Hasher()
        self.seed.__hash__(hasher)
        return hasher^


def container_hash_state() raises:
    var values = Dict[String, Int, ContainerHashState](state=ContainerHashState(37))
    values["b"] = 2
    values["a"] = 3
    var mapped = pipeline_values(values^).map(container_square).get()
    assert_equal(mapped.hasher().seed, 37)
    assert_equal(mapped["b"], 4)
    assert_equal(mapped["a"], 9)
    var filtered = pipeline_values(mapped^).filter(lambda (value: Int) -> Bool: value > 5).get()
    assert_equal(filtered.hasher().seed, 37)
    assert_equal(filtered["a"], 9)
    assert_equal(collect_list(filtered^), ["a"])

    var large = Dict[Int, Int, ContainerHashState](state=ContainerHashState(71))
    for key in range(1024):
        large[key] = key
    var reserved = _empty_dict_like[Int, Int, String, ContainerHashState](large)
    assert_equal(len(reserved), 0)
    assert_equal(reserved.hasher().seed, 71)
    var capacity = reserved._reserved()
    for key in range(len(large)):
        reserved[key] = String(key)
        assert_equal(reserved._reserved(), capacity)
    assert_equal(reserved[1023], "1023")
    assert_equal(large[1023], 1023)


def container_shapes() raises:
    var calls = 0
    def counted(value: Int) {mut calls} -> String:
        calls += 1
        return String(value)
    var values: List[Int] = [3, 1, 2]
    var stage = pipeline(values^).map(counted)
    comptime assert type_of(stage).V == List[String]
    assert_equal(calls, 3)  # Mapping completed before get.
    assert_equal(stage^.get(), ["3", "1", "2"])
    var empty = List[Int]()
    assert_equal(len(pipeline(empty^).map(counted).get()), 0)
    assert_equal(calls, 3)
    var xs: List[Int] = [2, 3]
    assert_equal(pipeline(container_generic(container_square, xs^)).map(container_text).get(), ["4", "9"])
    var ys: List[Int] = [0, 0, 0]
    assert_equal(pipeline(ys^).map(ContainerMapCounter(0)).get(), [1, 2, 3])
    var a: Array[Int, 3] = [3, 1, 2]
    var b = pipeline(a^).elements().map(container_text).get()
    comptime assert type_of(b) == Array[String, 3]
    assert_equal(collect_list(b^), ["3", "1", "2"])
    var zero = Array[Int, 0](fill=0)
    var no_items = pipeline(zero^).elements().map(counted).get()
    comptime assert type_of(no_items) == Array[String, 0]
    assert_equal(len(no_items), 0)
    assert_equal(calls, 3)
    # Exercise several constructor batches and the last partial batch with
    # one mutable receiver. Its state must advance exactly once per slot.
    var fixed = Array[Int, 67](fill_with=lambda (i: Int) -> Int: i)
    var numbered = pipeline(fixed^).elements().map(ContainerMapCounter(0)).get()
    for i in range(len(numbered)):
        assert_equal(numbered[i], 2 * i + 1)
    var deque = Deque[Int](capacity=8, min_capacity=4, maxlen=3, shrink=False)
    deque.append(4)
    deque.append(1)
    deque.append(2)
    var mapped_deque = pipeline(deque^).map(as_unary(container_text)).get()
    comptime assert type_of(mapped_deque) == Deque[String]
    assert_equal(mapped_deque._min_capacity, 4)
    assert_equal(mapped_deque._shrink, False)
    mapped_deque.append("new")  # The original bound still evicts from the left.
    assert_equal(collect_list(mapped_deque^), ["1", "2", "new"])
    var linked = LinkedList[Int]()
    linked.append(3)
    linked.append(1)
    var mapped_linked = pipeline(linked^).map(container_text).get()
    comptime assert type_of(mapped_linked) == LinkedList[String]
    assert_equal(collect_list(mapped_linked^), ["3", "1"])
    var dict = Dict[String, Int, DefaultHashBuilder[DefaultComptimeHasher]]()
    dict["b"] = 2
    dict["a"] = 1
    dict["b"] = 3
    var mapped_dict = pipeline_values(dict^).map(container_text).get()
    comptime assert type_of(mapped_dict) == Dict[String, String, DefaultHashBuilder[DefaultComptimeHasher]]
    assert_equal(mapped_dict["b"], "3")
    assert_equal(collect_list(mapped_dict^), ["b", "a"])
    var kw = StringDict[Int]()
    kw["x"] = 4
    var mapped_kw = pipeline_values(kw^).map(container_text).get()
    comptime assert type_of(mapped_kw) == StringDict[String]
    assert_equal(mapped_kw["x"], "4")
    var once = pipeline(Optional(2)).map(ContainerMapOnce()).get()
    assert_equal(once.take(), 3)
    assert_equal(Bool(pipeline(Optional[Int]()).map(counted).get()), False)
    assert_equal(calls, 3)
    var success = Result[Int, String](Ok(4))
    var mapped_success = pipeline(success^).map(container_text).get()
    comptime assert type_of(mapped_success) == Result[String, String]
    assert_equal(mapped_success^._take_ok(), "4")
    var failure = Result[Int, String](Err(String("absent")))
    var mapped_failure = pipeline(failure^).map(counted).get()
    assert_equal(mapped_failure^._take_err(), "absent")
    assert_equal(calls, 3)
    var custom = pipeline[CellFamily](Cell(5)).map(container_text).get()
    assert_equal(custom^.take(), "5")
    var explicit: List[Int] = [2, 3]
    assert_equal(pipeline[ListFamily](explicit^).map(container_square).get(), [4, 9])


def container_origins(anchor: List[Int]) raises:
    def view(value: Int) {anchor} -> type_of(Span(anchor)):
        return Span(anchor)
    var xs: List[Int] = [1, 2]
    var views = container_generic(view, xs^)
    assert_equal(views[0][0], 11)
    assert_equal(views[1][1], 12)
    var a: Array[Int, 2] = [1, 2]
    var array_views = pipeline(a^).elements().map(view).get()
    assert_equal(array_views[1][0], 11)


def container_cleanup() raises:
    var drops = ArcPointer(0)
    var caught = False
    var xs: List[ContainerMapItem] = [ContainerMapItem(0, drops), ContainerMapItem(1, drops), ContainerMapItem(2, drops), ContainerMapItem(3, drops)]
    try:
        _ = container_generic_raised(container_checked, xs^)
    except error:
        comptime assert type_of(error) == ContainerMapFailure
        assert_equal(error.at, 2)
        caught = True
    assert_equal(caught, True)
    assert_equal(drops[], 6)  # Four inputs and two constructed outputs.
    drops[] = 0
    caught = False
    var array: Array[ContainerMapItem, 4] = [ContainerMapItem(0, drops), ContainerMapItem(1, drops), ContainerMapItem(2, drops), ContainerMapItem(3, drops)]
    try:
        _ = pipeline(array^).elements().map(container_checked).get()
    except error:
        comptime assert type_of(error) == ContainerMapFailure
        caught = True
    assert_equal(caught, True)
    assert_equal(drops[], 6)
    drops[] = 0
    caught = False
    var dict = Dict[String, ContainerMapItem]()
    dict["a"] = ContainerMapItem(0, drops)
    dict["b"] = ContainerMapItem(1, drops)
    dict["c"] = ContainerMapItem(2, drops)
    dict["d"] = ContainerMapItem(3, drops)
    try:
        _ = pipeline_values(dict^).map(container_checked).get()
    except error:
        comptime assert type_of(error) == ContainerMapFailure
        caught = True
    assert_equal(caught, True)
    assert_equal(drops[], 6)
    def stop(value: Int) raises StopIteration -> Int:
        raise StopIteration()
    caught = False
    try:
        _ = pipeline(Optional(1)).raising[StopIteration]().map(stop).get()
    except error:
        comptime assert type_of(error) == StopIteration
        caught = True
    assert_equal(caught, True)
    caught = False
    try:
        var fixed: Array[Int, 2] = [1, 2]
        _ = pipeline(fixed^).elements().raising[StopIteration]().map(stop).get()
    except error:
        comptime assert type_of(error) == StopIteration
        caught = True
    assert_equal(caught, True)
    def checked_cell(value: Int) raises ContainerMapFailure -> Int:
        raise ContainerMapFailure(value)
    caught = False
    try:
        _ = pipeline[CellFamily](Cell(7)).raising[ContainerMapFailure]().map(checked_cell).get()
    except error:
        comptime assert type_of(error) == ContainerMapFailure
        assert_equal(error.at, 7)
        caught = True
    assert_equal(caught, True)


def container_more_cleanup() raises:
    var drops = ArcPointer(0)
    var keys = ArcPointer(0)
    var dict = Dict[ContainerMapKey, ContainerMapItem]()
    dict[ContainerMapKey(7, keys)] = ContainerMapItem(1, drops)
    dict[ContainerMapKey(8, keys)] = ContainerMapItem(2, drops)
    var caught = False
    try:
        _ = pipeline_values(dict^).map(container_checked).get()
    except error:
        comptime assert type_of(error) == ContainerMapFailure
        caught = True
    assert_equal(caught, True)
    assert_equal(keys[], 2)
    assert_equal(drops[], 3)
    drops[] = 0
    var deque = Deque[ContainerMapItem]()
    deque.append(ContainerMapItem(1, drops))
    deque.append(ContainerMapItem(2, drops))
    caught = False
    try:
        _ = pipeline(deque^).map(container_checked).get()
    except error:
        comptime assert type_of(error) == ContainerMapFailure
        caught = True
    assert_equal(caught, True)
    assert_equal(drops[], 3)
    drops[] = 0
    var linked = LinkedList[ContainerMapItem]()
    linked.append(ContainerMapItem(1, drops))
    linked.append(ContainerMapItem(2, drops))
    caught = False
    try:
        _ = pipeline(linked^).map(as_unary(container_checked)).get()
    except error:
        comptime assert type_of(error) == ContainerMapFailure
        caught = True
    assert_equal(caught, True)
    assert_equal(drops[], 3)
    drops[] = 0
    var kw = StringDict[ContainerMapItem]()
    kw["a"] = ContainerMapItem(1, drops)
    kw["b"] = ContainerMapItem(2, drops)
    caught = False
    try:
        _ = pipeline_values(kw^).map(container_checked).get()
    except error:
        comptime assert type_of(error) == ContainerMapFailure
        caught = True
    assert_equal(caught, True)
    assert_equal(drops[], 3)
    drops[] = 0
    var a = Array[ContainerMapItem, 2](fill_with=lambda (i: Int) {drops} -> ContainerMapItem: ContainerMapItem(i, drops))
    def keep(var x: ContainerMapItem) -> ContainerMapItem:
        return ContainerMapItem(x.value * 2, x.drops)
    var b = pipeline(a^).elements().map(keep).get()
    assert_equal(drops[], 2)
    assert_equal(b[1].value, 2)
    _ = b^
    assert_equal(drops[], 4)


def main() raises:
    container_shapes()
    container_hash_state()
    container_origins([11, 12])
    container_cleanup()
    container_more_cleanup()
    print("container map: shape, eager calls, origins, moves, exact errors, external families")
