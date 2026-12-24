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


def _for_step[A: Movable & Deinitable, F: AnyType, E: Movable & Deinitable,
              origin: ImmOrigin,
              apply: def(var Int, var A, F) raises E thin -> A](
    var value: A, index: Int, function: Pointer[F, origin]
) raises E -> A:
    return apply(index, value^, function[])
