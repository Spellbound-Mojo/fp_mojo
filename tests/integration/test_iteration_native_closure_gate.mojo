"""Mojo 1.3 native iterators accept and repeatedly invoke owned closures."""
from std.iter import Iterator
from std.testing import assert_equal

@fieldwise_init
struct NativeClosureIterator[F: def(Int) -> Int](Iterator):
    comptime Element = Int
    var callback: Self.F
    def __next__(mut self) raises StopIteration -> Int:
        return self.callback(1)

def main() raises:
    var offset = 2
    def callback(value: Int) {var offset} -> Int:
        return value + offset
    var values = NativeClosureIterator(callback)
    assert_equal(next(values), 3)
    assert_equal(next(values), 3)
