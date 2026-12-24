"""Count consecutive equal readings, preserving their original order."""

from std.iter import next
from fp.iteration import iterated, run_lengths


def main() raises:
    var readings: List[Int] = [2, 2, 1, 2]
    var runs = run_lengths(readings^)
    var first = next(runs)
    print(first[0], first[1])
    for value, count in runs^:
        print(value, count)

    var samples: List[Int] = [5, 5, 5, 7, 7]
    print(iterated(samples^).run_lengths().count())
