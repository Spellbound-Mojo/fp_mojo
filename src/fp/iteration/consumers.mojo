"""Ordered folds whose consumers borrow each element for a single step."""

from std.builtin.rebind import downcast, rebind_var
from fp._internal.errors import _Errors, _CommonError, _CommonErrorCompatible, _ErrorCompatible, _propagate_error
from fp.callables.products import _AppendTuple, _OptionalCell, _owned_cells
from fp.callables.invoke import _OnceUnaryAvailable, RepeatableBorrow, invoke_borrowed_repeated
from fp.callables.native import NativeUnary, _NativeBorrowMut
from fp.callables.protocols import UnaryContract, BorrowCallContract
from fp.callables._receiver import _unary_once_as
from ._accumulation import _Accumulate, _LiveAccumulator
from ._advance import _Source
from ._callbacks import _predicate_repeated
from ._terminal import _consume


comptime _Projects[F: BorrowCallContract & Movable & Deinitable, T: Movable & Deinitable] = (
    RepeatableBorrow[F] and F.Result == T
)
comptime _Tests[F: BorrowCallContract & Movable & Deinitable, T: Movable & Deinitable] = (
    F.Payload == T and _Projects[F, Bool]
)


trait Fold(_LiveAccumulator, Movable, Deinitable):
    """An ordered consumer that borrows inputs and owns its accumulator.

    Define `Input`, `Acc`, `start` and `step`. Override `live` to stop
    early and `finish` to turn the accumulator into a different `Out`.
    A consumer may hold mutable state, including native borrowed captures.
    Pair consumers with `left & right` to get a native pair of results.
    Each side stops independently. Both must accept the same input, and
    their errors must match unless one is `Never`.

    Examples:
        ```mojo
        var digits = accumulating(0, append_digit)
        var (number, size) = iterated(range(1, 5)).fold(digits^ & count())
        print(number, size)
        ```

    See also:
        `docs/examples/composable_folds.mojo`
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

    def take(deinit self, n: Int) -> _Limited[Self]:
        """Admit at most n inputs to this consumer, independently of siblings.

        Args:
            n: Maximum steps. A nonpositive limit still starts and finishes the child.

        Returns:
            A fold with the same answer type. Put take inside a filter to count
            accepted items, or outside to count every item tested.
        """
        return _Limited(self^, n)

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
        comptime assert _Projects[FoldProjection, Self.Input], "Fold.contramap: expected a repeatable projection to the child input"
        comptime assert _CommonErrorCompatible[Self.Error, FoldProjection.Failure], "Fold.contramap: incompatible errors"
        return _Projected(self^, function^)

    def filter_map[FoldProjection: BorrowCallContract & Movable & Deinitable](
        deinit self, var function: FoldProjection
    ) -> _Projected[Self, FoldProjection]:
        """Lend each present projection to this consumer, skipping absent values.

        Parameters:
            FoldProjection: A repeatable borrowed projection returning Optional of the child input.

        Args:
            function: The projection, invoked once per input while the child is live.

        Returns:
            A fold over the original inputs with the same answer and stopping rule.
        """
        comptime assert _Projects[FoldProjection, Optional[Self.Input]], "Fold.filter_map: expected a repeatable projection to Optional of the child input"
        comptime assert _CommonErrorCompatible[Self.Error, FoldProjection.Failure], "Fold.filter_map: incompatible errors"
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
        comptime assert _Tests[FoldPredicate, Self.Input], "Fold.filter: expected a repeatable Bool predicate of the input"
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

    def filter_map[FoldItem: Movable & Deinitable, FoldReturn: Movable & Deinitable, //, FoldFn: def(FoldItem) -> FoldReturn](
        deinit self, var function: FoldFn
    ) -> _Projected[Self, _NativeBorrowMut[FoldItem, FoldReturn, FoldFn]]:
        """Project each input and skip absent values with a native function."""
        return self^.filter_map(_NativeBorrowMut[FoldItem, FoldReturn, FoldFn](function^))

    def filter_map[FoldItem: Movable & Deinitable, FoldReturn: Movable & Deinitable, //, FoldFailure: Movable & Deinitable, FoldFn: def(FoldItem) raises FoldFailure -> FoldReturn](
        deinit self, var function: FoldFn
    ) -> _Projected[Self, _NativeBorrowMut[FoldItem, FoldReturn, FoldFn, False, FoldFailure, True]]:
        """Project each input and skip absent values, preserving the native error."""
        return self^.filter_map(_NativeBorrowMut[FoldItem, FoldReturn, FoldFn, False, FoldFailure, True](function^))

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
        return _Pair[Self, OtherFold](self^, right^, None)


@fieldwise_init
struct _Accumulated[T: Movable & Deinitable, K: _Accumulate,
                    project: def(ref T) thin -> K.Item](Fold):
    # The policy consumes its operand. Only the projection knows whether
    # it needs to copy the borrowed input or can produce an independent value.
    comptime Input = Self.T
    comptime Acc = Self.K.Acc
    comptime Error = Self.K.Error

    def start(mut self) raises Self.Error -> Self.Acc:
        return Self.K.start()

    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return Self.K.live(acc)

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) raises Self.Error -> Self.Acc:
        return Self.K.combine(acc^, Self.project(item))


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

    Examples:
        ```mojo
        var digits = accumulating(0, append_digit)
        var (number, size) = iterated(range(1, 5)).fold(digits^ & count())
        print(number, size)
        ```

    See also:
        `docs/examples/composable_folds.mojo`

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
struct _Limited[C: Fold](Fold, _StructuredFold):
    comptime _Form[M: _ResultForm] = _FormOf[Self.C, M]
    var child: Self.C
    var limit: Int
    comptime Input = Self.C.Input
    # Demand is a static observation, so keep the remaining budget in Acc.
    comptime Acc = Tuple[Int, Self.C.Acc]
    comptime Out = Self.C.Out
    comptime Error = Self.C.Error

    def start(mut self) raises Self.Error -> Self.Acc:
        return (self.limit, self.child.start())

    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return acc[0] > 0 and Self.C.live(acc[1])

    def step(mut self, var acc: Self.Acc, ref item: Self.Input) raises Self.Error -> Self.Acc:
        var (remaining, state) = acc^
        return (remaining - 1, self.child.step(state^, item))

    def finish(deinit self, var acc: Self.Acc) raises Self.Error -> Self.Out:
        var (_, state) = acc^
        return self.child^.finish(state^)


# Input projections and final mappings preserve exactly the child's
# state and demand. A limit or a product changes that state.
# Finishing can change a summary's type. Parallel scratch follows
# the accumulator tree, while final destinations follow the output.
trait _StateForm:
    comptime _States[M: _ResultForm]: AnyType


comptime _StatesOf[C: Fold, M: _ResultForm] = (
    downcast[C, _StateForm]._States[M] if conforms_to(C, _StateForm) else M.Leaf[C.Acc]
)


trait _Transformed(Fold, _StateForm):
    comptime _States[M: _ResultForm] = _StatesOf[Self.Base, M]
    comptime Base: Fold
    comptime Acc = Self.Base.Acc
    comptime Child = _Component[Self.Base, Self.Error]


@fieldwise_init
struct _Mapped[C: Fold, F: UnaryContract & Movable & Deinitable](_Transformed):
    var child: Self.C
    var function: Self.F
    comptime Input = Self.C.Input
    comptime Base = Self.C
    comptime Out = Self.F.Out
    comptime Error = _CommonError[Self.C.Error, Self.F.Error]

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
struct _Projected[C: Fold, F: BorrowCallContract & Movable & Deinitable, filtering: Bool = False](_Transformed, _StructuredFold):
    comptime _Form[M: _ResultForm] = _FormOf[Self.C, M]
    var child: Self.C
    var function: Self.F
    comptime Input = downcast[Self.F.Payload, Movable & Deinitable]
    comptime Base = Self.C
    comptime Out = Self.C.Out
    comptime Error = _CommonError[Self.C.Error, Self.F.Failure]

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
        elif Self.F.Result == Self.C.Input:
            return Self.Child.step(self.child, acc^, rebind[Self.C.Input](value))
        else:
            # The child borrows the present payload. _Keep would consume it.
            # Compare the full types first so a child's own Optional stays intact.
            comptime assert Self.F.Result == Optional[Self.C.Input]
            ref present = rebind[Optional[Self.C.Input]](value)
            if not present:
                return acc^
            return Self.Child.step(self.child, acc^, present.value())

    def finish(deinit self, var acc: Self.Acc) raises Self.Error -> Self.Out:
        return Self.Child.finish(self.child^, acc^)


# A target can distribute storage over a product without inspecting
# Tuple layout or touching the consumer's lifecycle and accumulator.
trait _ResultForm:
    comptime Leaf[T: Movable & Deinitable]: AnyType
    comptime Pair[A: AnyType, B: AnyType]: AnyType


trait _StructuredFold:
    comptime _Form[M: _ResultForm]: AnyType


comptime _FormOf[C: Fold, M: _ResultForm] = (
    downcast[C, _StructuredFold]._Form[M] if conforms_to(C, _StructuredFold) else M.Leaf[C.Out]
)


trait _PairedFold(Fold, _StructuredFold, _StateForm):
    comptime First: Fold
    comptime Second: Fold


struct _Pair[L: Fold, R: Fold, P: Movable & Deinitable = NoneType](_PairedFold):
    comptime First = Self.L
    comptime Second = Self.R
    comptime _States[M: _ResultForm] = M.Pair[_StatesOf[Self.L, M], _StatesOf[Self.R, M]]
    comptime _Form[M: _ResultForm] = M.Pair[_FormOf[Self.L, M], _FormOf[Self.R, M]]
    # A plain product has no classifier. Both routes share lifecycle and demand.
    var left: Self.L
    var right: Self.R
    var predicate: Self.P
    comptime Input = Self.L.Input
    comptime Acc = Tuple[Self.L.Acc, Self.R.Acc]
    comptime Out = Tuple[Self.L.Out, Self.R.Out]
    comptime _Errors = _CommonError[Self.L.Error, Self.R.Error]
    comptime Error = Self._Errors if Self.P == NoneType else _CommonError[
        Self._Errors, downcast[Self.P, BorrowCallContract].Failure]

    comptime Left = _Component[Self.L, Self.Error]
    comptime Right = _Component[Self.R, Self.Error]

    @staticmethod
    def validate() -> Bool:
        comptime assert Self.L.Input == Self.R.Input, "fold: paired consumers must borrow the same input"
        comptime assert _CommonErrorCompatible[Self.L.Error, Self.R.Error], "fold: incompatible consumer errors"
        return True

    def __init__(out self, var left: Self.L, var right: Self.R, var predicate: Self.P):
        comptime assert Self.validate()
        comptime if Self.P != NoneType:
            comptime F = downcast[Self.P, BorrowCallContract & Movable & Deinitable]
            comptime assert _Tests[F, Self.Input], "partition: expected a repeatable Bool predicate of the input"
            comptime assert _ErrorCompatible[Self.Error, F.Failure], "partition: incompatible predicate error"
        self.predicate = predicate^
        self.left = left^
        self.right = right^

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
        var send_left = True
        var send_right = True
        comptime if Self.P != NoneType:
            comptime F = downcast[Self.P, BorrowCallContract & Movable & Deinitable]
            comptime assert _Tests[F, Self.Input]
            comptime assert _ErrorCompatible[Self.Error, F.Failure]
            send_left = _predicate_repeated[Self.Input, F, origin_of(self.predicate), Self.Error](
                item, Pointer(to=rebind[F](self.predicate)))
            send_right = not send_left
        if send_left:
            a = Self.Left.advance(self.left, a^, item)
        if send_right:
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
    """Consume a source once and share each item among the active consumers.

    With one consumer, you get its answer directly. With several, you get
    a flat tuple in argument order. A pair built with `&` stays nested.

    Stops before another pull once the answer is settled. An error skips
    all later steps and finishing. Only source exhaustion ends a pull.

    Examples:
        ```mojo
        var (total, n, low, high) = iterated(range(1, 5)).fold(sum(), count(), minimum(), maximum())
        print(total, n, low.value(), high.value())
        ```

    See also:
        `docs/examples/composable_folds.mojo`

    Parameters:
        V: A native iterator or owned iterable.
        C: The consumer, including its captured origins.

    Args:
        source: The remaining source, consumed at its current position.
        consumer: The fold description, consumed once.

    Returns:
        One answer per consumer, including on empty input.

    Raises:
        The exact error from initialization, a step or finishing.
    """
    var initial = consumer.start()
    var acc = _consume[C, C.Input, V, C.Error, Pointer[C, origin_of(consumer)],
        _step[C, origin_of(consumer)]](Pointer(to=consumer), initial^, source^)
    return consumer^.finish(acc^)


comptime _Answer[C: Fold]: Movable & Deinitable = C.Out
comptime _Failure[C: Fold]: Movable & Deinitable = C.Error
comptime _Slot[C: Fold]: Movable & Deinitable = _OptionalCell[C]


struct _Together[*Cs: Fold]:
    """Build a left-associated product before entering the ordinary fold."""
    comptime Answers = Self.Cs.Map[_Answer]()
    comptime Out = Tuple[*Self.Answers]
    comptime Error = _Errors[*Self.Cs.Map[_Failure]()].First
    comptime Slots = Self.Cs.Map[_Slot]()

    @staticmethod
    def run[i: Int, V: Movable & Deinitable, C: Fold](
        var source: V, var current: C, mut cells: Tuple[*Self.Slots]
    ) raises Self.Error -> Self.Out:
        comptime if i == Self.Cs.length:
            comptime assert C.Input == _Source[V].Element
            comptime assert C.Out == Self.Out and C.Error == Self.Error
            try:
                var result = fold(source^, current^)
                return rebind_var[Self.Out](result^)
            except error:
                _propagate_error[Self.Error](error^)
        else:
            comptime assert _Pair[C, Self.Cs[i]].validate()
            # Each slot is filled once and consumed at its unique static index.
            comptime assert Self.Slots[i] == Optional[Self.Cs[i]]
            var next = rebind[Optional[Self.Cs[i]]](cells[i]).unsafe_take()
            var product = current^ & next^
            comptime if i == 1:
                return Self.run[i + 1](source^, product^, cells)
            else:
                # Append one answer. A tuple returned by a child stays intact.
                comptime Append = _AppendTuple[Self.Cs[i].Out, *Self.Answers.Slice[0, i]()]
                return Self.run[i + 1](source^, product^.map(Append()), cells)


def fold[V: Movable & Deinitable, *Cs: Fold](
    var source: V, var *consumers: *Cs
) raises _Together[*Cs].Error -> _Together[*Cs].Out where Cs.length >= 2:
    """Run multiple consumers in one traversal, returning one result per argument.

    Parameters:
        V: An iterator or owned iterable.
        Cs: Consumers with the same input and compatible errors.

    Args:
        source: The remaining source, consumed once.
        consumers: Owned consumers, visited from left to right while live.

    Returns:
        A flat tuple of answers in argument order, including on empty input.

    Raises:
        The first native error, skipping later work.
    """
    var cells = _owned_cells(Tuple(*consumers^))
    comptime G = _Together[*Cs]
    comptime assert G.Slots[0] == Optional[Cs[0]]
    var first = rebind[Optional[Cs[0]]](cells[0]).unsafe_take()
    return G.run[1](source^, first^, cells)
