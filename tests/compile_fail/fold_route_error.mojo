# error: partition: incompatible predicate error
from fp.iteration import count, partition
from support.consumers import Observed


def positive(x: Int) raises Int -> Bool:
    return x > 0


def main():
    var seed = 0
    _ = partition(positive, count(), Observed[Int, Error, origin_of(seed)](Pointer(to=seed)))
