# error: no matching method in call to 'reduce'
from fp import iterated

def add(var a: Int, var b: Int) -> Int:
    return a + b

def main() raises:
    _ = iterated(range(3)).reduce(add, initial=0)
