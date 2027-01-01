"""Reuse native callables, stateful Capture owners, and Kleisli chains across FP surfaces."""
from std.testing import assert_equal, assert_true
from fp.algebra import ResultFamily
from fp.callables import BinarySignature, BorrowSignature, mut_ref
from fp.data import Capture, Err, Ok, Result
from fp.functions import as_binary, as_unary, kleisli, pipeline
from fp.iteration import iterated, traverse


def add(var a: Int, var b: Int) -> Int:
    return a + b


def parse_cents(text: String) -> Result[Int, String]:
    try:
        return Ok(Int(text))
    except:
        return Err("invalid cents: " + text)


def check_positive(value: Int) -> Result[Int, String]:
    if value <= 0:
        return Err("must be positive: " + String(value))
    return Ok(value)


def format_dollars(cents: Int) -> String:
    return "$" + String(cents // 100) + "." + String(cents % 100)


def debit(mut budget: Int, var cost: Int) raises String -> Int:
    if cost > budget:
        raise String("short by ", cost - budget)
    budget -= cost
    return budget


def main() raises:
    # 1. Store owned closures and plain functions as reusable library callables.
    var tag = String("ORD-")

    def label(var id: Int) {var tag^} -> String:
        return tag + String(id)

    var tagger = as_unary(label^)
    var single = pipeline(Optional(42)).map(tagger).get_or("")
    var batch = iterated(range(1, 4)).map(tagger).to_list()
    var last = pipeline(99).then(tagger^).get()
    assert_equal(single, "ORD-42")
    assert_equal(batch, ["ORD-1", "ORD-2", "ORD-3"])
    assert_equal(last, "ORD-99")

    var sum_two = as_binary(add)
    var running = iterated(range(1, 5)).scan_left(0, sum_two).to_list()
    var min_cut = 150

    def expensive(value: Int) {min_cut} -> Bool:
        return value >= min_cut

    var is_large = BorrowSignature[Int, Bool].capture(expensive)
    var big = pipeline[List[Int]]([80, 250, 150, 40]).filter(is_large).get()
    assert_equal(running, [0, 1, 3, 6, 10])
    assert_equal(big, [250, 150])

    var currency = String("USD:")

    def pair_note(var a: Int, var b: Int) {var currency^} -> String:
        return currency + String(a + b)

    var note = BinarySignature[Int, Int, String].capture(pair_note^)
    assert_equal(note(30, 12), "USD:42")

    # 2. Wrap a mutating, raising native function in a reusable stateful Capture owner.
    var wallet = Capture[String]().stateful(debit, 100)
    var first_left = wallet.run(35).raise_on_err()
    assert_equal(first_left, 65)

    # Borrow with `mut_ref` so traversal updates state and stops on the first Err.
    var charges: List[Int] = [20, 50, 10]
    var outcome = pipeline(charges^).traverse(mut_ref(wallet)).get()
    assert_true(outcome.is_err())
    assert_equal(wallet.state(), 45)  # 65 - 20 succeeded; 50 failed cleanly without mutating
    var err_msg = outcome^.swap().raise_on_err()
    var final_budget = wallet^.into_state()
    assert_equal(err_msg, "short by 5")
    assert_equal(final_budget, 45)

    # 3. Compose a reusable Kleisli chain and share it across pipeline, iterated, and traverse.
    var price_chain = kleisli[ResultFamily[String]](parse_cents).then(check_positive).map(format_dollars)
    var raw: List[String] = ["125", "450"]
    var formatted = traverse(raw^, price_chain).raise_on_err()
    assert_equal(formatted, ["$1.25", "$4.50"])
    var bad = pipeline(String("-10")).then(price_chain).get()
    assert_true(bad.is_err())

    print("tagged:", single, last, "big:", big)
    print("wallet err:", err_msg, "remaining:", final_budget)
    print("kleisli:", formatted)
