"""One consuming terminal driver and native step/result adaptations.

Typed callback pointers preserve native owner origins and captured writes through
ControlFlow at O3. The final native callable bridge keeps its read convention:
changing that bridge to ref corrupts some captured-callable arguments at O0.
Existing state/error/origin clients cover both boundaries.
"""

from std.iter import Iterator
from std.builtin.rebind import rebind_var
from fp.data.control import Break, Continue, ControlFlow
from fp.iteration._advance import _next_optional


trait _LiveAccumulator:
    """The payload of a loop and whether a branch needs another input."""
    comptime Acc: Movable & Deinitable
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        ...


struct _AllLive[A: Movable & Deinitable](_LiveAccumulator):
    comptime Acc = Self.A
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool: return True


struct _Continuing[A: Movable & Deinitable, B: Movable & Deinitable](_LiveAccumulator):
    comptime Acc = ControlFlow[Self.B, Self.A]
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return acc.isa[Continue[Self.A]]()


@inline(.always)
def _consume[K: _LiveAccumulator, T: Movable & Deinitable, I: Iterator,
             E: AnyType, C: AnyType, apply: def(var K.Acc, var T, C) raises E thin -> K.Acc](
    context: C, var acc: K.Acc, var iterator: I
) raises E -> K.Acc:
    """Check liveness before each pull, including the first. Only the source
    can signal exhaustion. A callback raising StopIteration is still a failure.
    """
    comptime assert I.Element == T
    while K.live(acc):
        # Pull directly into the native payload. Wrapping each pull in an
        # Optional leaves tag checks in optimized map and projection loops.
        var value: T
        try:
            value = rebind_var[T](iterator.__next__())
        except:
            break
        acc = apply(acc^, value^, context)
    return acc^


# Keep the pointer to the caller's callback across a real call boundary.
# Inlining through its construction loses owned capture writes between
# successive find/any/all calls on Mojo 1.3 at O3 (test_terminal_repeated_state).
@inline(.never)
def _consume_borrowed[K: _LiveAccumulator, T: Movable & Deinitable, I: Iterator,
                      E: AnyType, F: AnyType, o: ImmOrigin,
                      apply: def(var K.Acc, var T, Pointer[F, origin=o]) raises E thin -> K.Acc](
    context: Pointer[F, origin=o], var acc: K.Acc, var iterator: I
) raises E -> K.Acc:
    return _consume[K, T, I, E, Pointer[F, origin=o], apply](context, acc^, iterator^)


def _control_step[A: Movable & Deinitable, B: Movable & Deinitable,
                  T: Movable & Deinitable, E: AnyType, F: AnyType, origin: ImmOrigin,
                  apply: def(var A, var T, F) raises E thin -> ControlFlow[B, A]](
    var state: ControlFlow[B, A], var value: T, function: Pointer[F, origin=origin]
) raises E -> ControlFlow[B, A]:
    return apply(state^.unwrap[Continue[A]]().into_payload(), value^, function[])


def _fold_until[A: Movable & Deinitable, B: Movable & Deinitable,
                T: Movable & Deinitable, I: Iterator, E: AnyType, F: AnyType,
                apply: def(var A, var T, F) raises E thin -> ControlFlow[B, A]](
    step: F, var initial: A, var iterator: I
) raises E -> ControlFlow[B, A]:
    return _consume_borrowed[_Continuing[A, B], T, I, E, F, origin_of(step),
        _control_step[A, B, T, E, F, origin_of(step), apply]](
        Pointer(to=step), ControlFlow[B, A](Continue(initial^)), iterator^)


def _fold_step[A: Movable & Deinitable, T: Movable & Deinitable,
               E: AnyType, F: AnyType, origin: ImmOrigin,
               apply: def(var A, var T, F) raises E thin -> A](
    var accumulator: A, var value: T, function: Pointer[F, origin=origin]
) raises E -> A:
    return apply(accumulator^, value^, function[])


def _fold_left[A: Movable & Deinitable, T: Movable & Deinitable,
               I: Iterator, E: AnyType, F: AnyType,
               apply: def(var A, var T, F) raises E thin -> A](
    step: F, var initial: A, var iterator: I
) raises E -> A:
    return _consume_borrowed[_AllLive[A], T, I, E, F, origin_of(step),
        _fold_step[A, T, E, F, origin_of(step), apply]](
        Pointer(to=step), initial^, iterator^)


def _reduce_optional[T: Movable & Deinitable, I: Iterator, E: AnyType,
                     F: AnyType,
                     apply: def(var T, var T, F) raises E thin -> T](
    step: F, var iterator: I
) raises E -> Optional[T]:
    var first = _next_optional[T, I](iterator)
    if not first:
        return None
    var initial = first.take()
    return Optional(_fold_left[T, T, I, E, F, apply](step, initial^, iterator^))


def _find_step[T: Movable & Deinitable, E: AnyType, F: AnyType, origin: ImmOrigin,
               apply: def(T, F) raises E thin -> Bool](
    var state: ControlFlow[T, Tuple[]], var value: T, predicate: Pointer[F, origin=origin]
) raises E -> ControlFlow[T, Tuple[]]:
    if apply(value, predicate[]):
        return ControlFlow[T, Tuple[]](Break(value^))
    return state^


def _find[T: Movable & Deinitable, I: Iterator, E: AnyType,
          F: AnyType, apply: def(T, F) raises E thin -> Bool](
    predicate: F, var source: I
) raises E -> Optional[T]:
    var result = _consume_borrowed[_Continuing[Tuple[], T], T, I, E, F, origin_of(predicate),
        _find_step[T, E, F, origin_of(predicate), apply]](
        Pointer(to=predicate), ControlFlow[T, Tuple[]](Continue(Tuple())), source^)
    if result.isa[Break[T]]():
        return Optional(result^.unwrap[Break[T]]().into_payload())
    return None


def _quantify_step[T: Movable & Deinitable, E: AnyType, F: AnyType, origin: ImmOrigin,
                   apply: def(T, F) raises E thin -> Bool](
    var state: ControlFlow[Bool, Bool], var value: T, predicate: Pointer[F, origin=origin]
) raises E -> ControlFlow[Bool, Bool]:
    var stop_value = state^.unwrap[Continue[Bool]]().into_payload()
    if apply(value, predicate[]) == stop_value:
        return ControlFlow[Bool, Bool](Break(stop_value))
    return ControlFlow[Bool, Bool](Continue(stop_value))


def _quantify[T: Movable & Deinitable, I: Iterator, E: AnyType,
              F: AnyType, apply: def(T, F) raises E thin -> Bool](
    predicate: F, var source: I, stop_value: Bool
) raises E -> Bool:
    var result = _consume_borrowed[_Continuing[Bool, Bool], T, I, E, F, origin_of(predicate),
        _quantify_step[T, E, F, origin_of(predicate), apply]](
        Pointer(to=predicate), ControlFlow[Bool, Bool](Continue(stop_value)), source^)
    if result.isa[Break[Bool]]():
        return result^.unwrap[Break[Bool]]().into_payload()
    return not result^.unwrap[Continue[Bool]]().into_payload()


def _append[T: Movable & Deinitable](
    var values: List[T], var value: T, context: Tuple[]
) -> List[T]:
    values.append(value^)
    return values^


def _collect_list[T: Movable & Deinitable, I: Iterator](var source: I) -> List[T]:
    return _fold_left[List[T], T, I, Never, Tuple[], _append[T]](
        Tuple(), List[T](), source^)
