# error: invalid call to 'accumulating'
from fp.iteration import accumulating


def add(var state: Int, var item: Int) -> Int:
    return state + item


def main():
    _ = accumulating(0, add)
