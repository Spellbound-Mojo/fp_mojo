from fp.iteration import all, any, count, iterated, maximum, minimum, sum


def negative(x: Int) -> Bool:
    return x < 0


def even(x: Int) -> Bool:
    return x % 2 == 0


def main() raises:
    var stats = (sum() & count()) & (minimum() & maximum())
    var (totals, bounds) = iterated(range(1, 5)).fold(stats^)
    print(totals[0], totals[1], bounds[0].value(), bounds[1].value())

    var values: List[Int] = [2, -4, 5, 8]
    var (has_negative, all_even) = iterated(values^).fold(any(negative) & all(even))
    print(has_negative, all_even)
