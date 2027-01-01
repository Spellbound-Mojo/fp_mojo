# error: no matching function in call to 'reduce'
from fp.iteration import reduce

def add(var a: Int, var b: Int) -> Int:
    return a + b

def main() raises:
    _ = reduce(range(3), add, initial=0)
