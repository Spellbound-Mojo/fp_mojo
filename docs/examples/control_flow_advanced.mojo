"""Move-only carries, typed loop errors, and compile-time unrolling with `fp.control`."""
from std.testing import assert_equal
from fp.control import fori_loop, scan, while_loop


# Move-only carry: never copied as it moves through each step.
struct Ledger(Movable, Deinitable):
    var balance: Int
    var entries: Int

    def __init__(out self, balance: Int, entries: Int):
        self.balance = balance
        self.entries = entries


@fieldwise_init
struct Overdraft(Copyable, Equatable):
    var step: Int
    var deficit: Int


def has_funds(ledger: Ledger) -> Bool:
    return ledger.balance >= 15


def pay_fee(var ledger: Ledger) -> Ledger:
    return Ledger(ledger.balance - 15, ledger.entries + 1)


def deposit_index(var index: Int, var ledger: Ledger) -> Ledger:
    return Ledger(ledger.balance + (index + 1) * 10, ledger.entries + 1)


def apply_delta(var ledger: Ledger, var delta: Int) -> Tuple[Ledger, Int]:
    var next_balance = ledger.balance + delta
    return (Ledger(next_balance, ledger.entries + 1), next_balance)


def checked_debit(var index: Int, var balance: Int) raises Overdraft -> Int:
    var cost = (index + 1) * 10
    if cost > balance:
        raise Overdraft(index, cost - balance)
    return balance - cost


def main() raises:
    # 1. Thread a move-only carry through a statically unrolled `fori_loop` (0..4)
    #    and then drain it with `while_loop`—zero copies of `Ledger`.
    var funded = fori_loop[0, 4, unroll=0](deposit_index, Ledger(0, 0))
    assert_equal(funded.balance, 100)  # 10 + 20 + 30 + 40
    assert_equal(funded.entries, 4)

    var remaining = while_loop(has_funds, pay_fee, funded^)
    assert_equal(remaining.balance, 10)  # 100 - 6 * 15
    assert_equal(remaining.entries, 10)

    # 2. Fully unrolled fixed-length `scan` over a move-only carry.
    var deltas: List[Int] = [5, -3, 12, -4]
    var (final_ledger, history) = scan[static_length=4, unroll=0](
        apply_delta, remaining^, deltas^
    )
    assert_equal(final_ledger.balance, 20)
    assert_equal(final_ledger.entries, 14)
    assert_equal(history, [15, 12, 24, 20])

    # 3. Chunked unrolling (`unroll=2`) on dynamic bounds with typed error stop.
    var failed_step = -1
    var failed_deficit = -1
    try:
        _ = fori_loop[unroll=2](0, 5, checked_debit, 25)
    except err:
        failed_step = err.step
        failed_deficit = err.deficit
    # index 0: 25 - 10 = 15; index 1: 15 < 20 -> raises Overdraft(1, 5)
    assert_equal(failed_step, 1)
    assert_equal(failed_deficit, 5)

    # 4. Mutating local state safely via explicit `{mut ...}` borrow capture.
    var observed_sum = 0

    def track(var index: Int, var acc: Int) {mut observed_sum} -> Int:
        var next = acc + index * 2
        observed_sum += next
        return next

    var final_acc = fori_loop(1, 5, track, 0)
    assert_equal(final_acc, 20)       # 2 + 4 + 6 + 8
    assert_equal(observed_sum, 40)    # 2 + 6 + 12 + 20

    print("ledger:", final_ledger.balance, "entries:", final_ledger.entries, "history:", history)
    print("overdraft step:", failed_step, "deficit:", failed_deficit)
    print("tracked acc:", final_acc, "observed:", observed_sum)
