"""Keyed folds share the dictionary family's ordered value traversal."""
from std.collections import KeyElement
from std.builtin.rebind import downcast
from fp._internal.errors import _CommonError, _CommonErrorCompatible, _ErrorCompatible
from fp.algebra.collections import _DictFamily
from fp.callables.invoke import invoke_borrowed_repeated, RepeatableBorrow
from fp.callables.protocols import BorrowCallContract, Unary
from fp.callables.native import _NativeBorrowMut
from .consumers import Fold, _Component

comptime _Group[C: Fold] = Optional[Tuple[C, C.Acc]]


struct _FinishGroup[C: Fold, E: Movable & Deinitable](Unary, Defaultable):
    comptime Arg = _Group[Self.C]
    comptime Out = Self.C.Out
    comptime Error = Self.E

    def call(self, var arg: Self.Arg) raises Self.Error -> Self.Out:
        var (consumer, state) = arg.take()
        return _Component[Self.C, Self.Error].finish(consumer^, state^)


@fieldwise_init
struct _Grouped[P: BorrowCallContract & Movable & Deinitable, F: BorrowCallContract & Movable & Deinitable](Fold):
    comptime Input = downcast[Self.P.Payload, Movable & Deinitable]
    comptime K = downcast[Self.P.Result, KeyElement & Deinitable]
    comptime C = downcast[Self.F.Result, Fold]
    comptime Acc = Dict[Self.K, _Group[Self.C]]
    comptime Out = Dict[Self.K, Self.C.Out]
    comptime Error = _CommonError[Self.P.Failure, _CommonError[Self.F.Failure, Self.C.Error]]
    comptime Child = _Component[Self.C, Self.Error]
    var key: Self.P
    var make: Self.F

    def start(mut self) -> Self.Acc:
        return Self.Acc()

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) raises Self.Error -> Self.Acc:
        comptime assert RepeatableBorrow[Self.P] and Self.Input == Self.P.Payload
        comptime assert RepeatableBorrow[Self.F] and Self.F.Payload == Self.Input and Self.C == Self.F.Result
        comptime assert Self.Input == Self.C.Input and Self.K == Self.P.Result
        comptime assert _ErrorCompatible[Self.Error, Self.P.Failure]
        comptime assert _ErrorCompatible[Self.Error, Self.F.Failure]
        var key = invoke_borrowed_repeated[Self.Error](item, self.key)
        # An empty slot defers the factory until the first equal key. The
        # table owns the original key, including for noncopyable keys.
        ref slot = acc.setdefault(key^, None)
        # A throwing step leaves no stale owner in the dictionary.
        var child: Self.C
        var state: Self.C.Acc
        if slot:
            (child, state) = slot.unsafe_take()
        else:
            child = invoke_borrowed_repeated[Self.Error](item, self.make)
            state = Self.Child.start(child)
        state = Self.Child.advance(child, state^, rebind[Self.C.Input](item))
        slot = Optional((child^, state^))
        return acc^

    def finish(deinit self, var acc: Self.Acc) raises Self.Error -> Self.Out:
        comptime H = type_of(acc.hasher())
        return _DictFamily[Self.K, _Group[Self.C], H].map(
            _FinishGroup[Self.C, Self.Error](), acc^)


def group_by[T: Movable & Deinitable, K: KeyElement & Deinitable, C: Fold, //,
             X: Movable & Deinitable, P: def(T) raises X -> K,
             E: Movable & Deinitable, F: def() raises E -> C](
    var key: P, var make_consumer: F
) -> _Grouped[_NativeBorrowMut[T, K, P, False, X, True], _NativeBorrowMut[T, C, F, True, E, True]]:
    """Build a fold with one fresh consumer per key, returning a native Dict.

    Examples:
        ```mojo
        var groups = iterated(range(1, 8)).fold(group_by(remainder, totals))
        print(groups[1][0], groups[1][1])
        ```

    See also:
        `docs/examples/composable_folds.mojo`

    Parameters:
        T: Input type borrowed by both the classifier and each consumer.
        K: Owned dictionary key type.
        C: Fold built for each distinct key.
        X: Native error of the key function.
        P: Concrete key function, including its captures.
        E: Native error of the factory.
        F: Concrete zero-argument factory, including its captures.

    Args:
        key: Project a key once per input, even for groups that have settled.
        make_consumer: Build a new consumer only on first seeing a key.

    Returns:
        A fold finishing in first-seen key order. Storage grows with distinct
        keys and their states. An empty input produces an empty dictionary.
        Callback and consumer errors must match unless one is Never.
    """
    comptime assert T == C.Input, "group_by: key and consumer must borrow the same input"
    comptime assert _CommonErrorCompatible[E, C.Error] and _CommonErrorCompatible[X, _CommonError[E, C.Error]], "group_by: incompatible errors"
    return _Grouped(_NativeBorrowMut[T, K, P, False, X, True](key^),
                    _NativeBorrowMut[T, C, F, True, E, True](make_consumer^))
