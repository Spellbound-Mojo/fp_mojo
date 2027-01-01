"""Dictionary folds release keys before callbacks and retain unvisited values."""

from std.collections import StringDict
from std.memory import ArcPointer
from std.testing import assert_equal, assert_false

from fp.effects import Reader, run
from fp.functions import pipeline
from fp.iteration import any, count, fold, group_by
from test_container_map import ContainerMapItem, ContainerMapKey


def entries(keys: ArcPointer[Int], drops: ArcPointer[Int]) -> Dict[ContainerMapKey, ContainerMapItem]:
    var table = Dict[ContainerMapKey, ContainerMapItem]()
    for i in range(1, 4):
        table[ContainerMapKey(i, keys)] = ContainerMapItem(i, drops)
    return table^


def first_match() raises:
    var keys = ArcPointer(0)
    var drops = ArcPointer(0)
    var trace = ArcPointer(List[Int]())
    def select(var item: ContainerMapItem) {keys, trace} -> Optional[ContainerMapItem]:
        trace[].append(keys[])
        return Optional(item^)
    var found = pipeline(entries(keys, drops)).values().find_map(select).get()
    assert_equal(trace[], [3])
    assert_equal(drops[], 2)
    assert_equal(found.value().value, 1)
    _ = found^
    assert_equal(drops[], 3)


def deferred() raises:
    var keys = ArcPointer(0)
    var drops = ArcPointer(0)
    var calls = ArcPointer(0)
    def later(item: ContainerMapItem) {calls} -> Reader[Int].Pure[Bool]:
        calls[] += 1
        return Reader[Int].pure(item.value == 2)
    var pending = pipeline(entries(keys, drops)).values().find_effect(later).get()
    assert_equal(keys[], 3)
    assert_equal(drops[], 0)
    assert_equal(calls[], 0)
    var found = run[Reader[Int]](pending^, 0)
    assert_equal(calls[], 2)
    assert_equal(drops[], 2)
    assert_equal(found.value().value, 2)
    _ = found^
    assert_equal(drops[], 3)

    var bound = pipeline(entries(keys, drops)).values().fold_effect(0)
    assert_equal(keys[], 6)
    assert_equal(drops[], 3)
    _ = bound^
    assert_equal(drops[], 6)


def failure() raises:
    var keys = ArcPointer(0)
    var drops = ArcPointer(0)
    def fail(var total: Int, var item: ContainerMapItem) raises Int -> Int:
        if item.value == 2:
            raise total * 10 + item.value
        return total + item.value
    var code = 0
    try:
        _ = pipeline(entries(keys, drops)).values().raising[Int]().fold_left(0, fail).get()
    except error:
        comptime assert type_of(error) == Int
        code = error
    assert_equal(code, 12)
    assert_equal(keys[], 3)
    assert_equal(drops[], 3)


def composed() raises:
    var keys = ArcPointer(0)
    var drops = ArcPointer(0)
    var seen = ArcPointer(List[Int]())
    def is_second(item: ContainerMapItem) raises Int {keys, seen} -> Bool:
        if keys[] != 3:
            raise keys[]
        seen[].append(item.value)
        return item.value == 2

    var answers = pipeline(entries(keys, drops)).values().raising[Int]().fold(
        any(is_second) & count[ContainerMapItem]()
    ).get()
    assert_equal(answers[0], True)
    assert_equal(answers[1], 3)
    assert_equal(seen[], [1, 2])
    assert_equal(drops[], 3)


def grouped_keys(keys: ArcPointer[Int]) raises:
    def key(item: Int) {keys} -> ContainerMapKey:
        return ContainerMapKey(item % 3, keys)

    def make() -> type_of(count()):
        return count()

    var groups = fold(range(10), group_by(key, make))
    assert_equal(keys[], 7)
    assert_equal(len(groups), 3)


def main() raises:
    var released = ArcPointer(0)
    grouped_keys(released)
    assert_equal(released[], 10)
    composed()
    first_match()
    deferred()
    failure()
    var drops = ArcPointer(0)
    var table = StringDict[ContainerMapItem]()
    table["b"] = ContainerMapItem(2, drops)
    table["a"] = ContainerMapItem(1, drops)
    def absent(var item: ContainerMapItem) -> Optional[Int]:
        return None
    assert_false(pipeline(table^).values().find_map(absent).get())
    assert_equal(drops[], 2)
    assert_equal(pipeline(StringDict[Int]()).values().sum().get(), 0)
