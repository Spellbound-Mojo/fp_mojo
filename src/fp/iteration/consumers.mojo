"""Ordered folds whose consumers borrow each element for a single step."""

from std.builtin.rebind import rebind_var
from fp._internal.errors import _CommonError, _CommonErrorCompatible, _ErrorCompatible, _propagate_error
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
        comptime assert _ErrorCompatible[Self.E, Self.C.Error]
        if not Self.C.live(acc):
            return acc^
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
