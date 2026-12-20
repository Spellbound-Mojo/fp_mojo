from fp.iteration import iterated
from fp.data import Result, Err
from std.testing import assert_equal


def check[v: ImmOrigin, e: ImmOrigin](owner: Span[Int, v], other: Span[Int, e]) raises:
    comptime View = type_of(owner)
    comptime Failure = type_of(other)
    def keep(var value: View) -> Optional[View]: return Optional(value)
    def fail(var error: Failure) -> Result[View, Failure]: return Err(error)
    var keep_pointer: def(var View) thin -> Optional[View] = keep
    var fail_pointer: def(var Failure) thin -> Result[View, Failure] = fail
    var output = iterated(List[View]([owner])).traverse(keep_pointer)
    comptime assert type_of(output) == Optional[List[View]]
    assert_equal(Pointer(to=output.value()[0][0]) == Pointer(to=owner[0]), True)
    var failed = iterated(List[Failure]([other])).traverse(fail_pointer)
    comptime assert type_of(failed) == Result[List[View], Failure]
    var error = failed^.swap().to_optional()
    assert_equal(Pointer(to=error.value()[0]) == Pointer(to=other[0]), True)
    var discarded = iterated(List[Failure]([other])).traverse_void(fail_pointer)
    comptime assert type_of(discarded) == Result[NoneType, Failure]
    var void_error = discarded^.swap().to_optional()
    assert_equal(Pointer(to=void_error.value()[0]) == Pointer(to=other[0]), True)


def main() raises:
    var owner: List[Int] = [3]
    var other: List[Int] = [7]
    check(Span(owner), Span(other))
