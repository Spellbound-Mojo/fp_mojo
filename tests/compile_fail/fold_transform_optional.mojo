# error: Fold.filter_map: expected a repeatable projection to Optional of the child input
from fp.iteration import count


def value(x: Int) -> Int:
    return x


def main():
    _ = count().filter_map(value)
