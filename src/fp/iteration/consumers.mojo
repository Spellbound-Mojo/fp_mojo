"""Ordered folds whose consumers borrow each element for a single step."""

from std.builtin.rebind import downcast, rebind_var
from fp._internal.errors import _CommonError, _CommonErrorCompatible, _ErrorCompatible, _propagate_error
from fp.callables.invoke import _OnceUnaryAvailable, RepeatableBorrow, invoke_borrowed_repeated
from fp.callables.native import NativeUnary, _NativeBorrowMut
from fp.callables.protocols import UnaryContract, BorrowCallContract
from fp.callables._receiver import _unary_once_as
from ._accumulation import _LiveAccumulator
from ._advance import _Source
from ._terminal import _consume


trait Fold(_LiveAccumulator, Movable, Deinitable):
    """An ordered consumer that borrows inputs and owns its accumulator.

    Define `Input`, `Acc`, `start` and `step`. Override `live` to stop
    early and `finish` to turn the accumulator into a different `Out`.
    A consumer may hold mutable state, including native borrowed captures.
    Pair consumers with `left & right` to get a native pair of results.
    Each side stops independently. Both must accept the same input, and
    their errors must match unless one is `Never`.
    """
    comptime Input: Movable & Deinitable
    """The exact input type, including any origins."""
    comptime Out: Movable & Deinitable = Self.Acc
    """The final result, defaulting to the accumulator."""
    comptime Error: Movable & Deinitable = Never
    """The exact native error shared by initialization, steps and finishing."""

    def start(mut self) raises Self.Error -> Self.Acc:
        """Initialize once before the first pull, even for an empty source.

        Returns:
            The initial accumulator.

        Raises:
            The consumer's native error before any input is pulled.
        """
        ...

    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        """Test demand without effects. Once false it must stay false.

        Args:
            acc: Current state, borrowed for inspection.

        Returns:
            True if another input can still change the answer.
        """
        return True

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) raises Self.Error -> Self.Acc:
        """Process a borrowed item while this consumer still needs input.

        Args:
            acc: Current accumulator, consumed.
            item: The input, borrowed only for this step.

        Returns:
            The next accumulator.

        Raises:
            The consumer's native error, ending traversal immediately.
        """
        ...

    # The default returns only acc. Use an ordinary consuming receiver
    # so even an unused consumer's owned captures are destroyed.
    def finish(var self, var acc: Self.Acc) raises Self.Error -> Self.Out:
        """Produce the answer once after successful traversal.

        Args:
            acc: The final accumulator, consumed.

        Returns:
            The owned answer. By default this moves the accumulator through.

        Raises:
            The consumer's native error during finalization.
        """
        comptime assert Self.Out == Self.Acc, "fold: supply finish when Out differs from Acc"
        return rebind_var[Self.Out](acc^)

    def map[FoldMapper: UnaryContract & Movable & Deinitable](
        deinit self, var function: FoldMapper
    ) -> _Mapped[Self, FoldMapper]:
        """Transform the final answer once, including on empty input.

        Parameters:
            FoldMapper: A callable that can consume the result once.

        Args:
            function: Transform the owned result after successful finishing.

        Returns:
            A fold with unchanged input and stopping behavior.
        """
        comptime assert _OnceUnaryAvailable[FoldMapper] and FoldMapper.Arg == Self.Out, "Fold.map: expected a function of the final answer"
        comptime assert _CommonErrorCompatible[Self.Error, FoldMapper.Error], "Fold.map: incompatible errors"
        return _Mapped(self^, function^)

    def contramap[FoldProjection: BorrowCallContract & Movable & Deinitable](
        deinit self, var function: FoldProjection
    ) -> _Projected[Self, FoldProjection]:
        """Borrow each input and project it once for this entire fold.

        Parameters:
            FoldProjection: A repeatable borrowing function producing the child input.

        Args:
            function: The stored projection, consumed without invocation.

        Returns:
            A fold over the projection's input with the same final answer.
        """
        comptime assert RepeatableBorrow[FoldProjection] and FoldProjection.Result == Self.Input, "Fold.contramap: expected a repeatable projection to the child input"
        comptime assert _CommonErrorCompatible[Self.Error, FoldProjection.Failure], "Fold.contramap: incompatible errors"
        return _Projected(self^, function^)

    def filter[FoldPredicate: BorrowCallContract & Movable & Deinitable](
        deinit self, var predicate: FoldPredicate
    ) -> _Projected[Self, FoldPredicate, True]:
        """Run this fold only on accepted inputs, leaving siblings unaffected.

        Parameters:
            FoldPredicate: A repeatable test of this fold's borrowed input.

        Args:
            predicate: The stored predicate, consumed without invocation.

        Returns:
            A fold with the same input and answer types.
        """
        comptime assert RepeatableBorrow[FoldPredicate] and FoldPredicate.Payload == Self.Input and FoldPredicate.Result == Bool, "Fold.filter: expected a repeatable Bool predicate of the input"
        comptime assert _CommonErrorCompatible[Self.Error, FoldPredicate.Failure], "Fold.filter: incompatible errors"
        return _Projected[Self, FoldPredicate, True](self^, predicate^)

    # --- iterator expansion syntax (generated) ---
    # Generated by scripts/generate_plain_overloads.py; algorithms live in the operation owners.

    def map[FoldAnswer: Movable & Deinitable, FoldReturn: Movable & Deinitable, //, FoldFn: def(var FoldAnswer) -> FoldReturn](
        deinit self, var function: FoldFn
    ) -> _Mapped[Self, NativeUnary[FoldAnswer, FoldReturn, Never, FoldFn, False]]:
        """Transform the owned answer with a native function."""
        return self^.map(NativeUnary[FoldAnswer, FoldReturn, Never, FoldFn, False](function^))

    def map[FoldAnswer: Movable & Deinitable, FoldReturn: Movable & Deinitable, //, FoldFailure: Movable & Deinitable, FoldFn: def(var FoldAnswer) raises FoldFailure -> FoldReturn](
        deinit self, var function: FoldFn
    ) -> _Mapped[Self, NativeUnary[FoldAnswer, FoldReturn, FoldFailure, FoldFn, True]]:
        """Transform the owned answer, preserving the native error."""
        return self^.map(NativeUnary[FoldAnswer, FoldReturn, FoldFailure, FoldFn, True](function^))

    def contramap[FoldItem: Movable & Deinitable, FoldReturn: Movable & Deinitable, //, FoldFn: def(FoldItem) -> FoldReturn](
        deinit self, var function: FoldFn
    ) -> _Projected[Self, _NativeBorrowMut[FoldItem, FoldReturn, FoldFn]]:
        """Project each borrowed input with a native function."""
        return self^.contramap(_NativeBorrowMut[FoldItem, FoldReturn, FoldFn](function^))

    def contramap[FoldItem: Movable & Deinitable, FoldReturn: Movable & Deinitable, //, FoldFailure: Movable & Deinitable, FoldFn: def(FoldItem) raises FoldFailure -> FoldReturn](
        deinit self, var function: FoldFn
    ) -> _Projected[Self, _NativeBorrowMut[FoldItem, FoldReturn, FoldFn, False, FoldFailure, True]]:
        """Project each borrowed input, preserving the native error."""
        return self^.contramap(_NativeBorrowMut[FoldItem, FoldReturn, FoldFn, False, FoldFailure, True](function^))

    def filter[FoldItem: Movable & Deinitable, FoldReturn: Movable & Deinitable, //, FoldFn: def(FoldItem) -> FoldReturn](
        deinit self, var predicate: FoldFn
    ) -> _Projected[Self, _NativeBorrowMut[FoldItem, FoldReturn, FoldFn], True]:
        """Test each borrowed input with a native function."""
        return self^.filter(_NativeBorrowMut[FoldItem, FoldReturn, FoldFn](predicate^))

    def filter[FoldItem: Movable & Deinitable, FoldReturn: Movable & Deinitable, //, FoldFailure: Movable & Deinitable, FoldFn: def(FoldItem) raises FoldFailure -> FoldReturn](
        deinit self, var predicate: FoldFn
    ) -> _Projected[Self, _NativeBorrowMut[FoldItem, FoldReturn, FoldFn, False, FoldFailure, True], True]:
        """Test each borrowed input, preserving the native error."""
        return self^.filter(_NativeBorrowMut[FoldItem, FoldReturn, FoldFn, False, FoldFailure, True](predicate^))
    # --- end iterator expansion syntax ---

    def __and__[OtherFold: Fold](deinit self, var right: OtherFold) -> _Pair[Self, OtherFold]:
        """Pair two folds with independent demand, visiting the left side first.

        Parameters:
            OtherFold: Another consumer of the same input with a compatible error.

        Args:
            right: Second consumer, consumed with the first.

        Returns:
            A fold yielding a pair of answers in operand order.
        """
        comptime assert Self.Input == OtherFold.Input, "fold: paired consumers must borrow the same input"
        comptime assert _CommonErrorCompatible[Self.Error, OtherFold.Error], "fold: incompatible consumer errors"
        return _Pair(self^, right^)


@fieldwise_init
struct _Seeded[A: Movable & Deinitable, T: Movable & Deinitable, E: Movable & Deinitable,
               F: def(var A, T) raises E -> A](Fold):
    # start borrows the consumer. Move the seed out exactly once while
    # the stored function stays in place for every subsequent step.
    var initial: Optional[Self.A]
    var function: Self.F
    comptime Input = Self.T
    comptime Acc = Self.A
    comptime Error = Self.E

    def start(mut self) -> Self.Acc:
        return self.initial.take()

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) raises Self.Error -> Self.Acc:
        return self.function(acc^, item)


def accumulating[A: Movable & Deinitable, T: Movable & Deinitable, //,
                 E: Movable & Deinitable, F: def(var A, T) raises E -> A](
    var seed: A, var step: F
) -> _Seeded[A, T, E, F]:
    """Build a fold from an owned seed and a step that borrows each item.

    Parameters:
        A: Type of the accumulator and final answer.
        T: The input type, inferred from the step's borrowed argument.
        E: The exact step error, including Never for a pure step.
        F: Native step function with its stored captures.

    Args:
        seed: Initial accumulator, returned unchanged on empty input.
        step: Consume the accumulator and borrow the item, returning the next accumulator.

    Returns:
        A consumer that stays live until exhaustion. Any step error ends the fold.
    """
    return _Seeded[A, T, E, F](Optional(seed^), step^)


# Mojo cannot unify two symbolic error types in one try block. Adapt each
# native receiver once, admitting only the selected type and Never.
struct _Component[C: Fold, E: Movable & Deinitable]:
    @staticmethod
    def start(mut c: Self.C) raises Self.E -> Self.C.Acc:
        comptime assert _ErrorCompatible[Self.E, Self.C.Error]
        try:
            return c.start()
        except error:
            _propagate_error[Self.E](error^)

    @staticmethod
    def advance(mut c: Self.C, var acc: Self.C.Acc, ref item: Self.C.Input) raises Self.E -> Self.C.Acc:
        if not Self.C.live(acc):
            return acc^
        return Self.step(c, acc^, item)

    @staticmethod
    def step(mut c: Self.C, var acc: Self.C.Acc, ref item: Self.C.Input) raises Self.E -> Self.C.Acc:
        comptime assert _ErrorCompatible[Self.E, Self.C.Error]
        try:
            return c.step(acc^, item)
        except error:
            _propagate_error[Self.E](error^)

    @staticmethod
    def finish(var c: Self.C, var acc: Self.C.Acc) raises Self.E -> Self.C.Out:
        comptime assert _ErrorCompatible[Self.E, Self.C.Error]
        try:
            return c^.finish(acc^)
        except error:
            _propagate_error[Self.E](error^)


@fieldwise_init
struct _Mapped[C: Fold, F: UnaryContract & Movable & Deinitable](Fold):
    var child: Self.C
    var function: Self.F
    comptime Input = Self.C.Input
    comptime Acc = Self.C.Acc
    comptime Out = Self.F.Out
    comptime Error = _CommonError[Self.C.Error, Self.F.Error]
    comptime Child = _Component[Self.C, Self.Error]

    def start(mut self) raises Self.Error -> Self.Acc:
        return Self.Child.start(self.child)

    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return Self.C.live(acc)

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) raises Self.Error -> Self.Acc:
        return Self.Child.step(self.child, acc^, item)

    def finish(deinit self, var acc: Self.Acc) raises Self.Error -> Self.Out:
        comptime assert Self.C.Out == Self.F.Arg
        comptime assert _ErrorCompatible[Self.Error, Self.F.Error]
        var result = Self.Child.finish(self.child^, acc^)
        return _unary_once_as[Self.Error](self.function^, rebind_var[Self.F.Arg](result^))


@fieldwise_init
struct _Projected[C: Fold, F: BorrowCallContract & Movable & Deinitable, filtering: Bool = False](Fold):
    var child: Self.C
    var function: Self.F
    comptime Input = downcast[Self.F.Payload, Movable & Deinitable]
    comptime Acc = Self.C.Acc
    comptime Out = Self.C.Out
    comptime Error = _CommonError[Self.C.Error, Self.F.Failure]
    comptime Child = _Component[Self.C, Self.Error]

    def start(mut self) raises Self.Error -> Self.Acc:
        return Self.Child.start(self.child)

    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return Self.C.live(acc)

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) raises Self.Error -> Self.Acc:
        comptime assert Self.F.Payload == Self.Input and RepeatableBorrow[Self.F]
        comptime assert _ErrorCompatible[Self.Error, Self.F.Failure]
        var value = invoke_borrowed_repeated[Self.Error](item, self.function)
        comptime if Self.filtering:
            comptime assert Self.F.Result == Bool and Self.Input == Self.C.Input
            if not rebind[Bool](value):
                return acc^
            return Self.Child.step(self.child, acc^, rebind[Self.C.Input](item))
        else:
            comptime assert Self.F.Result == Self.C.Input
            return Self.Child.step(self.child, acc^, rebind[Self.C.Input](value))

    def finish(deinit self, var acc: Self.Acc) raises Self.Error -> Self.Out:
        return Self.Child.finish(self.child^, acc^)


@fieldwise_init
struct _Pair[L: Fold, R: Fold](Fold):
    var left: Self.L
    var right: Self.R
    comptime Input = Self.L.Input
    comptime Acc = Tuple[Self.L.Acc, Self.R.Acc]
    comptime Out = Tuple[Self.L.Out, Self.R.Out]
    comptime Error = _CommonError[Self.L.Error, Self.R.Error]

    comptime Left = _Component[Self.L, Self.Error]
    comptime Right = _Component[Self.R, Self.Error]

    def start(mut self) raises Self.Error -> Self.Acc:
        var a = Self.Left.start(self.left)
        var b = Self.Right.start(self.right)
        return (a^, b^)

    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return Self.L.live(acc[0]) or Self.R.live(acc[1])

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) raises Self.Error -> Self.Acc:
        comptime assert Self.R.Input == Self.Input
        var (a, b) = acc^
        a = Self.Left.advance(self.left, a^, item)
        b = Self.Right.advance(self.right, b^, rebind[Self.R.Input](item))
        return (a^, b^)

    def finish(deinit self, var acc: Self.Acc) raises Self.Error -> Self.Out:
        var (a, b) = acc^
        var first = Self.Left.finish(self.left^, a^)
        var second = Self.Right.finish(self.right^, b^)
        return (first^, second^)


def _step[C: Fold, o: MutOrigin](
    var acc: C.Acc, var item: C.Input, consumer: Pointer[C, o]
) raises C.Error -> C.Acc:
    return consumer[].step(acc^, item)


def fold[V: Movable & Deinitable, C: Fold](
    var source: V, var consumer: C
) raises C.Error -> C.Out where _Source[V].Element == C.Input:
    """Consume a source once, borrowing each item for the live consumer.

    Stops before another pull once the answer is settled. An error skips
    all later steps and finishing. Only source exhaustion ends a pull.

    Parameters:
        V: A native iterator or owned iterable.
        C: The consumer, including its captured origins.

    Args:
        source: The remaining source, consumed at its current position.
        consumer: The fold description, consumed once.

    Returns:
        The consumer's final result, including on empty input.

    Raises:
        The exact error from initialization, a step or finishing.
    """
    var initial = consumer.start()
    var acc = _consume[C, C.Input, V, C.Error, Pointer[C, origin_of(consumer)],
        _step[C, origin_of(consumer)]](Pointer(to=consumer), initial^, source^)
    return consumer^.finish(acc^)
