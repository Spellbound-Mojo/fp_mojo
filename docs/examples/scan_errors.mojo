"""Distinguish an input length mismatch from a failure in the scan step."""
from fp.control import scan, ScanError, ScanLengthError, ScanStepError
from fp.iteration import reduce
from std.testing import assert_equal


def add(var total: Int, var amount: Int) -> Int:
    return total + amount


def debit(var balance: Int, var price: Int) raises Int -> Tuple[Int, Int]:
    if price > balance:
        raise price - balance
    return (balance - price, balance - price)


def problem(var error: ScanError[Int]) -> Int:
    if error.isa[ScanLengthError]():
        ref mismatch = error[ScanLengthError]
        return mismatch.expected - mismatch.actual
    return error[ScanStepError[Int]].error


def main() raises:
    var prices: List[Int] = [4, 9]
    var total = reduce(prices.copy(), add)
    assert_equal(total, 13)
    for size in [3, 2]:
        var difference = 0
        try:
            _ = scan(debit, 10, prices.copy(), length=size)
        except error:
            difference = problem(error^)
        assert_equal(difference, 1 if size == 3 else 3)
        print(difference)
