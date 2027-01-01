# error: no matching method in call to 'map'
from fp.iteration import iterated


def twice(var x: Int) -> Int:
    return x * 2


def main():
    var pointer: def(var Int) thin -> Int = twice
    _ = iterated(range(4)).map[pointer]()
