# error: partition: expected a repeatable Bool predicate of the input
from fp.iteration import count, partition


def positive(x: Int) -> Bool:
    return x > 0


def main():
    _ = partition(positive, count[String](), count[String]())
