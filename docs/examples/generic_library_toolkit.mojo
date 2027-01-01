"""A reusable generic toolkit built with `fp.algebra.contracts`."""
from std.testing import assert_equal
from fp.algebra import (
    Applicative,
    ApplicativeError,
    Filterable,
    Functor,
    ListFamily,
    OptionalFamily,
    ResultFamily,
    Traversable,
    filter,
)
from fp.algebra.contracts import (
    FilterContract,
    MapContract,
    RecoverContract,
    TraverseContract,
)
from fp.callables import BorrowCallable, Unary, UnaryContract, as_unary
from fp.data import Err, Ok, Result
from fp.effects import Reader, ResultT, run
from fp.functions import Pipeline, pipeline


def transform_all[
    I: Functor, V: Movable & Deinitable, F: UnaryContract & Movable & Deinitable
](var value: V, var function: F) raises MapContract[I, V, F].Error -> MapContract[I, V, F].Out where MapContract[
    I, V, F
].InvocationCompatible:
    """Map over any Functor while forwarding exact output and error types."""
    return pipeline[I](value^).map(function^).get()


def keep_and_continue[
    I: Filterable, V: Movable & Deinitable, P: BorrowCallable
](var values: V, var predicate: P) raises FilterContract[I, V, P].Error -> Pipeline[
    FilterContract[I, V, P].Family, FilterContract[I, V, P].Out
] where FilterContract[I, V, P].Compatible and conforms_to(I.FilteredFamily, Functor):
    """Filter any Filterable and return a fluent Pipeline over the output family."""
    return Pipeline[FilterContract[I, V, P].Family, FilterContract[I, V, P].Out](
        filter[I](values^, predicate^)
    )


def validate_batch[
    S: Traversable, G: Applicative, V: Movable & Deinitable, F: UnaryContract & Movable & Deinitable
](var values: V, var check: F) raises TraverseContract[S, G, V, F].Error -> TraverseContract[
    S, G, V, F
].Out where TraverseContract[S, G, V, F].Compatible:
    """Traverse any Traversable into any Applicative target."""
    return pipeline[S](values^).traverse[G](check^).get()


def fallback_on_error[
    I: ApplicativeError, V: Movable & Deinitable, H: UnaryContract & Movable & Deinitable
](var value: V, var handler: H) raises RecoverContract[I, V, H].Error -> RecoverContract[
    I, V, H
].Out where RecoverContract[I, V, H].Compatible:
    """Recover an immediate or deferred error layer with one generic helper."""
    return pipeline[I](value^).recover(handler^).get()


def triple(var x: Int) -> Int:
    return x * 3


@fieldwise_init
struct Positive(BorrowCallable):
    comptime Payload = Int
    comptime Result = Bool

    def invoke(self, ref value: Int) -> Bool:
        return value > 0


@fieldwise_init
struct CheckLimit(Unary):
    comptime Arg = Int
    comptime Out = Result[Int, String]
    var cap: Int

    def call(self, var value: Int) -> Self.Out:
        if value > self.cap:
            return Err("above " + String(self.cap))
        return Ok(value)


@fieldwise_init
struct ErrorCode(Unary):
    comptime Arg = String
    comptime Out = Int

    def call(self, var err: String) -> Int:
        return -err.byte_length()


def main() raises:
    # 1. `transform_all` works across Optional, List, and Result unchanged.
    var opt_val = transform_all[OptionalFamily](Optional(7), as_unary(triple)).value()
    var list_vals = transform_all[ListFamily](List[Int]([1, 2, 3]), as_unary(triple))
    assert_equal(opt_val, 21)
    assert_equal(list_vals, [3, 6, 9])

    # 2. `keep_and_continue` returns a fluent Pipeline so callers can chain `.map`.
    var cleaned = keep_and_continue[ListFamily](List[Int]([-4, 2, 0, 5]), Positive()).map(triple).get()
    assert_equal(cleaned, [6, 15])

    # 3. `validate_batch` runs the same traversal into ResultFamily.
    var ok_batch = validate_batch[ListFamily, ResultFamily[String]](
        List[Int]([6, 15]), CheckLimit(20)
    ).raise_on_err()
    assert_equal(ok_batch, [6, 15])

    # 4. `fallback_on_error` works for both immediate Result and deferred ResultT[Reader].
    var immediate = fallback_on_error[ResultFamily[String]](
        Result[Int, String](Err(String("timeout"))), ErrorCode()
    ).raise_on_err()
    comptime Env = Reader[Int]
    comptime Deferred = ResultT[Env, String]
    var deferred = fallback_on_error[Deferred](
        Deferred.fail[Int](String("offline")), ErrorCode()
    )
    var deferred_val = run[Env](deferred^, 0).raise_on_err()
    assert_equal(immediate, -7)
    assert_equal(deferred_val, -7)

    print("mapped:", opt_val, list_vals)
    print("fluent cleaned:", cleaned, "validated:", ok_batch)
    print("recovered:", immediate, deferred_val)
