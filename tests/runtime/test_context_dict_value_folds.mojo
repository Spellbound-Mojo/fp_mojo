"""Folds over .values() read the dictionary's values in insertion order."""
from fp.functions import pipeline
from fp.iteration import count, sum
from fp.algebra import IntSumMonoid
from std.collections import StringDict
from std.testing import assert_equal
def twice(var value: Int) -> Int: return value * 2
def show(var value: Int) -> String: return String(value)
def add(var acc: Int, var value: Int) -> Int: return acc + value
def key(value: Int) -> Int: return value
def checked(var acc: Int, var value: Int) -> Optional[Int]:
    if value < 0: return None
    return acc + value
def main() raises:
    var data: List[Int] = [1, 2, 3]
    assert_equal(pipeline(data^).fold(sum() & count()).get(), (6, 3))
    var prices = Dict[String, Int]()
    prices["a"] = 10
    prices["b"] = 20
    prices["c"] = 5
    assert_equal(pipeline(prices.copy()).values().fold(sum() & count()).get(), (35, 3))
    assert_equal(pipeline(prices.copy()).values().sum().get(), 35)
    assert_equal(pipeline(prices.copy()).values().sum_by(twice).get(), 70)
    assert_equal(pipeline(prices.copy()).values().fold_map(show).get(), "10205")
    assert_equal(pipeline(prices.copy()).values().fold_map[IntSumMonoid](twice).get(), 70)
    assert_equal(pipeline(prices.copy()).values().fold_left(add, 1).get(), 36)
    assert_equal(pipeline(prices.copy()).values().max_by(key).get().value(), 20)
    assert_equal(pipeline(prices.copy()).values().fold_effect(0).run(checked).get().value(), 35)
    # Transformations still keep the dictionary and its keys.
    assert_equal(pipeline(prices.copy()).values().map(twice).get()["b"], 40)
    var named = StringDict[Int]()
    named["x"] = 3
    named["y"] = 4
    assert_equal(pipeline(named.copy()).values().fold(sum() & count()).get(), (7, 2))
    assert_equal(pipeline(named^).values().sum_by(twice).get(), 14)
