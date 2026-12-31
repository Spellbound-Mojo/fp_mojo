"""Shared consuming and resumable traversal with native step/result adaptations.

Typed callback pointers preserve native owner origins and captured writes through
ControlFlow at O3. The final native callable bridge keeps its read convention:
changing that bridge to ref corrupts some captured-callable arguments at O0.
Existing state/error/origin clients cover both boundaries.
"""

from std.iter import IterableOwned, Iterator, iter
from std.sys.info import size_of
from std.builtin.rebind import downcast, rebind_var
from ._accumulation import _Accumulate, _LiveAccumulator
from fp.data.control import Break, Continue, ControlFlow
from fp.iteration._advance import _Source, _source, _array_source, _output_list, _next_optional, _range_exhausted


struct _AllLive[A: Movable & Deinitable](_LiveAccumulator):
    comptime Acc = Self.A
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool: return True


struct _Continuing[A: Movable & Deinitable, B: Movable & Deinitable](_LiveAccumulator):
    comptime Acc = ControlFlow[Self.B, Self.A]
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return acc.isa[Continue[Self.A]]()


trait _Push:
    """Forward items until exhausted (True) or the consumer stops (False).

    A stopped inner traversal must stop its outer source before the next
    pull. Only _Resumable stages can forward a request to resume later.
    """
    comptime _Output: Movable & Deinitable
    def _drive[E: AnyType, Emit: def(var Self._Output) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        ...


trait _Resumable(_Push):
    """Keep the cursor after a stop or error and remember source exhaustion."""
    ...


struct _Running(_LiveAccumulator):
    comptime Acc = Bool
    @staticmethod
    def live(ref acc: Bool) -> Bool: return acc


@inline(.always)
def _emit[T: Movable & Deinitable, E: AnyType, Emit: def(var T) raises E -> Bool, o: MutOrigin](
    var running: Bool, var value: T, context: Pointer[Emit, o]
) raises E -> Bool:
    return context[](value^)


@inline(.always)
def _drive[T: Movable & Deinitable, I: Iterator, E: AnyType,
           Emit: def(var T) raises E -> Bool, resume: Bool = False, selecting: Bool = False](
    mut iterator: I, mut emit: Emit
) raises E -> Bool:
    comptime assert I.Element == T
    # A selection can skip a candidate and request another. A prefix can
    # also stop its source when it reaches its own end.
    # A consuming stage such as flatten may discard an unfinished inner
    # source. When resuming, use its stateful __next__ at that boundary.
    comptime if conforms_to(I, _Push) and (not resume or conforms_to(I, _Resumable)):
        comptime P = downcast[I, _Push]
        comptime assert P._Output == T
        # The iterator and the emitter name the same element through different
        # associated types. Recover its native callable witness after equality.
        comptime Fn = downcast[Emit, def(var P._Output) raises E -> Bool]
        return rebind[P](iterator)._drive[E, Fn, resume](rebind[Fn](emit))
    else:
        # Selection describes the immediate consumer of this cursor. Each
        # upstream stage makes its own choice. Only resumption propagates.
        return _pull[_Running, T, I, E, Pointer[Emit, origin_of(emit)],
                     _emit[T, E, Emit, origin_of(emit)], resume or selecting](Pointer(to=emit), True, iterator)


@inline(.always)
def _resume_next[T: Movable & Deinitable, I: Iterator](
    mut iterator: I
) raises StopIteration -> T:
    comptime assert conforms_to(I, _Resumable)
    var result = Optional[T]()
    def take(var value: T) {ref result} -> Bool:
        result = Optional(value^)
        return False
    if _drive[T, I, Never, type_of(take), True](iterator, take):
        raise StopIteration()
    # Only take can stop this traversal, after moving one value into result.
    return result.take()


@inline(.always)
def _consume[K: _LiveAccumulator, T: Movable & Deinitable, I: Movable & Deinitable,
             E: AnyType, C: AnyType, apply: def(var K.Acc, var T, C) raises E thin -> K.Acc](
    context: C, var acc: K.Acc, var source: I
) raises E -> K.Acc:
    """Check liveness before each pull, including the first. Only the source
    can signal exhaustion. A callback raising StopIteration is still a failure.
    """
    comptime assert _Source[I].Element == T
    comptime if _array_source[I]():
        # Keep the owning Array cursor in this frame. Moving it can destroy
        # transferred slots on Mojo 1.3. Lazy adapters still need _source.
        var cursor = iter(rebind_var[downcast[I, IterableOwned]](source^))
        return _pull[K, T, type_of(cursor), E, C, apply](context, acc^, cursor)
    elif conforms_to(_Source[I], _Push):
        var iterator = _source(source^)
        if not K.live(acc):
            return acc^
        # A captured reference cannot be consumed directly. Empty the cell
        # only across the user step, so an error leaves no stale owner.
        var state = Optional(acc^)
        def accept(var value: T) raises E {ref state, ref context} -> Bool:
            state = Optional(apply(state.unsafe_take(), value^, context))
            return K.live(state.value())
        _ = _drive[T, _Source[I], E, type_of(accept)](iterator, accept)
        return state.unsafe_take()
    else:
        var iterator = _source(source^)
        return _pull[K, T, _Source[I], E, C, apply](context, acc^, iterator)


@inline(.always)
def _pull[K: _LiveAccumulator, T: Movable & Deinitable, I: Iterator,
          E: AnyType, C: AnyType, apply: def(var K.Acc, var T, C) raises E thin -> K.Acc,
          search: Bool = False](
    context: C, var acc: K.Acc, mut iterator: I
) raises E -> K.Acc:
    comptime assert I.Element == T
    # Both loop shapes check once before the first pull and once per step.
    # During a search, test the consumer immediately after applying it.
    # Mojo 1.3 can then advance rejected candidates without a conditional
    # increment. Ordinary folds and maps keep the test at the loop head.
    if search and not K.live(acc):
        return acc^
    while search or K.live(acc):
        if search and _range_exhausted(iterator):
            break
        # Pull directly into the native payload. Wrapping each pull in an
        # Optional leaves tag checks in optimized map and projection loops.
        var value: T
        try:
            value = rebind_var[T](iterator.__next__())
        except:
            break
        acc = apply(acc^, value^, context)
        if search and not K.live(acc):
            break
    return acc^


@inline(.always)
def _consume_borrowed[K: _LiveAccumulator, T: Movable & Deinitable, I: Movable & Deinitable,
                      E: AnyType, F: AnyType, o: ImmOrigin,
                      apply: def(var K.Acc, var T, Pointer[F, origin=o]) raises E thin -> K.Acc](
    context: Pointer[F, origin=o], var acc: K.Acc, var iterator: I
) raises E -> K.Acc:
    comptime run = _consume[K, T, I, E, Pointer[F, origin=o], apply]
    comptime if size_of[F]() == 0:
        # No stored state. Keep upstream callbacks visible to the optimizer.
        return run(context, acc^, iterator^)
    else:
        # Inlining through pointer construction loses owned capture writes
        # between find/any/all calls at O3 on 1.3 (test_terminal_repeated_state).
        @inline(.never)
        def with_state(
            callback: Pointer[F, origin=o], var initial: K.Acc, var source: I
        ) raises E -> K.Acc:
            return run(callback, initial^, source^)
        return with_state(context, acc^, iterator^)


def _control_step[A: Movable & Deinitable, B: Movable & Deinitable,
                  T: Movable & Deinitable, E: AnyType, F: AnyType, origin: ImmOrigin,
                  apply: def(var A, var T, F) raises E thin -> ControlFlow[B, A]](
    var state: ControlFlow[B, A], var value: T, function: Pointer[F, origin=origin]
) raises E -> ControlFlow[B, A]:
    return apply(state^.unwrap[Continue[A]]().into_payload(), value^, function[])


def _fold_until[A: Movable & Deinitable, B: Movable & Deinitable,
                T: Movable & Deinitable, I: Movable & Deinitable, E: AnyType, F: AnyType,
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
               I: Movable & Deinitable, E: AnyType, F: AnyType,
               apply: def(var A, var T, F) raises E thin -> A](
    step: F, var initial: A, var iterator: I
) raises E -> A:
    return _consume_borrowed[_AllLive[A], T, I, E, F, origin_of(step),
        _fold_step[A, T, E, F, origin_of(step), apply]](
        Pointer(to=step), initial^, iterator^)


def _seed_or_combine[T: Movable & Deinitable, E: AnyType, F: AnyType,
                     apply: def(var T, var T, F) raises E thin -> T](
    var acc: Optional[T], var value: T, step: F
) raises E -> Optional[T]:
    if not acc:
        return Optional(value^)
    return Optional(apply(acc.unsafe_take(), value^, step))


def _reduce_optional[T: Movable & Deinitable, I: Movable & Deinitable, E: AnyType,
                     F: AnyType,
                     apply: def(var T, var T, F) raises E thin -> T](
    step: F, var source: I
) raises E -> Optional[T]:
    comptime if _array_source[I]():
        # Pull the seed inside the loop so the owning cursor stays in place.
        return _fold_left[Optional[T], T, I, E, F, _seed_or_combine[T, E, F, apply]](
            step, Optional[T](), source^)
    else:
        # A movable cursor can seed once and avoid a tag test on every item.
        var iterator = _source(source^)
        var first = _next_optional[T](iterator)
        if not first:
            return None
        return Optional(_fold_left[T, T, _Source[I], E, F, apply](step, first.unsafe_take(), iterator^))


def _find_step[T: Movable & Deinitable, E: AnyType, F: AnyType, origin: ImmOrigin,
               apply: def(T, F) raises E thin -> Bool](
    var state: ControlFlow[T, Tuple[]], var value: T, predicate: Pointer[F, origin=origin]
) raises E -> ControlFlow[T, Tuple[]]:
    if apply(value, predicate[]):
        return ControlFlow[T, Tuple[]](Break(value^))
    return state^


def _find[T: Movable & Deinitable, I: Movable & Deinitable, E: AnyType,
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


def _quantify[T: Movable & Deinitable, I: Movable & Deinitable, E: AnyType,
              F: AnyType, apply: def(T, F) raises E thin -> Bool](
    predicate: F, var source: I, stop_value: Bool
) raises E -> Bool:
    var result = _consume_borrowed[_Continuing[Bool, Bool], T, I, E, F, origin_of(predicate),
        _quantify_step[T, E, F, origin_of(predicate), apply]](
        Pointer(to=predicate), ControlFlow[Bool, Bool](Continue(stop_value)), source^)
    if result.isa[Break[Bool]]():
        return result^.unwrap[Break[Bool]]().into_payload()
    return not result^.unwrap[Continue[Bool]]().into_payload()


comptime _Append[B: Movable & Deinitable] = _AppendTo[
    B, List[B], List[B].__init__, List[B].append,
]


struct _AppendTo[
    B: Movable & Deinitable, A: Movable & Deinitable,
    create: def() thin -> A,
    append: def(mut A, var B) thin -> NoneType,
](_Accumulate):
    """Collect in order using the carrier's native consuming append."""
    comptime Acc = Self.A
    comptime Item = Self.B
    @staticmethod
    def start() -> Self.Acc:
        return Self.create()
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return True
    @staticmethod
    def combine(var acc: Self.Acc, var item: Self.Item) -> Self.Acc:
        return Self.step(acc^, item^, Tuple())
    @staticmethod
    def step(var acc: Self.Acc, var item: Self.Item, context: Tuple[]) -> Self.Acc:
        Self.append(acc, item^)
        return acc^


def _collect_list[T: Movable & Deinitable, I: Movable & Deinitable](var source: I) -> List[T]:
    var values = _output_list[T, T, Never](source)
    return _consume[_Append[T], T, I, Never, Tuple[], _Append[T].step](
        Tuple(), values^, source^)
