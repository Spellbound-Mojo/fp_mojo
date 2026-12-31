from fp.functions import pipeline
from fp.iteration import accumulating, all, any, count, iterated, maximum, minimum, sum


def negative(x: Int) -> Bool:
    return x < 0


def even(x: Int) -> Bool:
    return x % 2 == 0


@fieldwise_init
struct Order(Movable):
    var amount: Int
    var paid: Bool


def is_paid(order: Order) -> Bool:
    return order.paid


def amount(order: Order) -> Int:
    return order.amount


def summarize(var totals: Tuple[Int, Int]) -> String:
    return String(totals[1], " paid, total ", totals[0])


def append_digit(var number: Int, digit: Int) -> Int:
    return number * 10 + digit


def main() raises:
    var stats = (sum() & count()) & (minimum() & maximum())
    var (totals, bounds) = iterated(range(1, 5)).fold(stats^)
    print(totals[0], totals[1], bounds[0].value(), bounds[1].value())

    var values: List[Int] = [2, -4, 5, 8]
    var (has_negative, all_even) = iterated(values^).fold(any(negative) & all(even))
    print(has_negative, all_even)

    var orders = List[Order]()
    orders.append(Order(15, True))
    orders.append(Order(40, False))
    orders.append(Order(25, True))
    var paid = (sum() & count()).contramap(amount).filter(is_paid).map(summarize)
    var (n, summary) = pipeline(orders^).fold(count[Order]() & paid^).get()
    print(n, "orders,", summary)

    var digits = accumulating(0, append_digit)
    var (number, size) = iterated(range(1, 5)).fold(digits^ & count())
    print(number, size)
