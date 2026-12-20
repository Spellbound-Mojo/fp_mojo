"""Stored resource callbacks preserve independent external value/error borrows."""
from fp.effects import IO, Outcome, lift_resource, pure_resource, run_io
from std.testing import assert_equal


@fieldwise_init
struct Views[v: ImmOrigin, e: ImmOrigin](Copyable, Movable):
    var value: Span[Int,Self.v]
    var error: Span[Int,Self.e]
    var fail: Bool


def build[v: ImmOrigin, e: ImmOrigin](views: Views[v,e]) raises Span[Int,e] -> IO[Span[Int,e]].Pure[Span[Int,v]]:
    if views.fail: raise views.error
    return IO[Span[Int,e]].pure(views.value)


def borrow_views[v: ImmOrigin, e: ImmOrigin](values: Span[Int, v], errors: Span[Int, e]) raises:
    comptime V = type_of(values)
    comptime E = type_of(errors)
    comptime T = Views[v,e]
    var pointer: def(T) raises E thin -> IO[E].Pure[V] = build[v,e]
    for operation in range(3):
        for fail in range(2):
            var resource = lift_resource(pure_resource[E](T(values,errors,Bool(fail))))
            var outcome: Outcome[V,E]
            if operation == 0:
                outcome = run_io(resource^.use(pointer))
            elif operation == 1:
                outcome = run_io(resource^.eval_map(pointer).surround(IO[E].pure(values)))
            else:
                outcome = run_io(resource^.eval_tap(pointer).surround(IO[E].pure(values)))
            var result = outcome.take()
            assert_equal(result.is_err(),Bool(fail))
            if fail:
                var failure = result^._take_err()
                assert_equal(failure.errors.first()[0],71)
            else:
                assert_equal(result._ok().value[0],11)


def main() raises:
    var values: List[Int] = [11]
    var errors: List[Int] = [71]
    borrow_views(Span(values), Span(errors))
