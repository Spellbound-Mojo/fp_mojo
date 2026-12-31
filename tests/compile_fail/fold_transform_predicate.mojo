# error: Fold.filter: expected a repeatable Bool predicate of the input
from fp.iteration import count


def length(x: String) -> Bool:
    return x.byte_length() > 0


def main():
    _ = count().filter(length)
