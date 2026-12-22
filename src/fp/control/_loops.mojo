"""Native loop scheduling, shared by the functional control-flow facades."""
from fp._internal.errors import _ErrorCompatible, _forward, _propagate_error


def _while[A: Movable & Deinitable, P: AnyType, F: AnyType,
           PE: Movable & Deinitable, BE: Movable & Deinitable,
           test: def(A, P) raises PE thin -> Bool,
           step: def(F, var A) raises BE thin -> A,
           E: Movable & Deinitable](predicate: P, body: F, var value: A
) raises E -> A where _ErrorCompatible[E, PE] and _ErrorCompatible[E, BE]:
    # As in iteration._terminal, retain native pointers to receiver storage.
    # The last application boundary keeps its native read convention.
    var p = Pointer(to=predicate)
    var f = Pointer(to=body)

    # _forward borrows both arguments. The body must consume the carry
    # and propagate its admitted error through the same loop error type.
    def advance(receiver: F, var item: A) raises E -> A:
        try:
            return step(receiver, item^)
        except error:
            _propagate_error[E](error^)

    while _forward[E](test, value, p[]):
        value = advance(f[], value^)
    return value^


def _indexed[A: Movable & Deinitable, C: AnyType, E: Movable & Deinitable,
             step: def(var A, Int, C) raises E thin -> A,
             unroll: Int, static: Bool = False, lower_bound: Int = 0,
             upper_bound: Int = 0](lower: Int, upper: Int, context: C, var value: A
) raises E -> A:
    comptime assert unroll >= 0, "control: unroll must be nonnegative"
    comptime assert unroll != 0 or static, "control: full unrolling requires static bounds or static_length"
    comptime if unroll == 0:
        comptime for index in range(lower_bound, upper_bound):
            value = step(value^, index, context)
    else:
        var index = lower
        while index < upper:
            comptime for offset in range(unroll):
                if index < upper:
                    value = step(value^, index, context)
                    # index < upper <= Int.max proves this increment is safe.
                    index += 1
    return value^


def _for_step[A: Movable & Deinitable, F: AnyType, E: Movable & Deinitable,
              origin: ImmOrigin,
              apply: def(var Int, var A, F) raises E thin -> A](
    var value: A, index: Int, function: Pointer[F, origin]
) raises E -> A:
    return apply(index, value^, function[])
