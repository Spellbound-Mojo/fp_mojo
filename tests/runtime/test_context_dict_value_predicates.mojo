"""Effectful predicates see the selected dictionary values, in insertion order."""

from std.collections import KeyElement, StringDict
from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from fp.algebra import OptionalFamily
from fp.callables import BorrowCallable
from fp.functions import partial, pipeline
from fp.iteration import collect_list
from context_find_contract_support import Borrowed, Even


def above(limit: Int, value: Int) -> Optional[Bool]:
    return Optional(value > limit)


def native(value: Int) -> Optional[Bool]:
    return above(5, value)


@fieldwise_init
struct DictValuePredicate(BorrowCallable):
    comptime Payload = Int
    comptime Result = Optional[Bool]
    var seen: ArcPointer[List[Int]]

    def invoke(self, ref value: Int) -> Self.Result:
        self.seen[].append(value)
        if value < 0:
            return None
        return native(value)


def check_values[K: KeyElement & Copyable & Deinitable](values: Dict[K, Int]) raises:
    assert_true(pipeline(values.copy()).values().any_effect(native).get().value())
    assert_true(pipeline(values.copy()).values().all_effect(native).get().value())
    assert_equal(pipeline(values.copy()).values().find_effect(native).get().value().value(), 10)

    var seen = ArcPointer(List[Int]())
    assert_true(pipeline(values.copy()).values().any_effect(DictValuePredicate(seen)).get().value())
    assert_true(pipeline(values.copy()).values().all_effect(DictValuePredicate(seen)).get().value())
    var found = pipeline(values.copy()).values().find_effect(DictValuePredicate(seen)).get()
    assert_equal(found.value().value(), 10)
    assert_equal(seen[], [10, 10, 20, 10])

    var predicate = partial(above, 5)
    assert_true(pipeline(values.copy()).values().any_effect(predicate).get().value())
    assert_true(pipeline(values.copy()).values().all_effect(predicate).get().value())
    var first = pipeline(values.copy()).values().find_effect[OptionalFamily](predicate).get()
    assert_equal(first.value().value(), 10)
    assert_false(predicate(1).value())


def check_origins[v: ImmOrigin, e: ImmOrigin](ref[v] value: Int, ref[e] failure: Int) raises:
    comptime Predicate = Borrowed[OptionalFamily, v, e]
    var values = Dict[String, Pointer[Int, v]]()
    values["first"] = Pointer(to=value)
    var caught = False
    var matched = False
    try:
        var found = pipeline(values^).values().find_effect(Predicate(Pointer(to=failure))).get()
        comptime assert type_of(found) == Optional[Optional[Pointer[Int, v]]]
        matched = found.value().value() == Pointer(to=value)
    except error:
        comptime assert type_of(error) == Pointer[Int, e]
        caught = error == Pointer(to=failure)
    assert_equal(caught, value < 0)
    assert_equal(matched, value >= 0)


def main() raises:
    var prices = Dict[String, Int]()
    prices["b"] = 10
    prices["a"] = 20
    var named = StringDict[Int]()
    named["b"] = 10
    named["a"] = 20
    var numbers = Dict[Int, Int]()
    numbers[1] = 10
    numbers[2] = 20
    check_values(prices)
    check_values(numbers)

    check_origins(10, 1)
    check_origins(-10, 1)

    var predicate = partial(above, 5)
    assert_true(pipeline(named.copy()).values().any_effect(predicate).get().value())
    assert_true(pipeline(named.copy()).values().all_effect(predicate).get().value())
    assert_equal(pipeline(named^).values().find_effect(predicate).get().value().value(), 10)

    # The unselected terminal still sees the keys in native iteration order.
    var seen = ArcPointer(List[Int]())
    assert_false(pipeline(numbers.copy()).any_effect(DictValuePredicate(seen)).get().value())
    assert_equal(seen[], [1, 2])
    assert_equal(collect_list(numbers^), [1, 2])
    var keys = Dict[Int, String]()
    keys[6] = "six"
    assert_true(pipeline(keys.copy()).any_effect(predicate).get().value())
    assert_equal(pipeline(keys^).find_effect(Even[OptionalFamily]()).get().value().value(), 6)

    seen[].clear()
    var empty = StringDict[Int]()
    assert_false(pipeline(empty.copy()).values().any_effect(DictValuePredicate(seen)).get().value())
    assert_true(pipeline(empty.copy()).values().all_effect(DictValuePredicate(seen)).get().value())
    assert_false(pipeline(empty^).values().find_effect(DictValuePredicate(seen)).get().value())
    assert_equal(len(seen[]), 0)

    prices["a"] = -20
    prices["c"] = 30
    assert_false(pipeline(prices^).values().all_effect(DictValuePredicate(seen)).get())
    assert_equal(seen[], [10, -20])
