"""Describe independent operations without choosing an executor."""

from fp.callables.protocols import Binary, Unary
from ._stages import _StaticMaps, stage as _stage
from fp.iteration._selection import _ValidGuard
from fp.iteration._views import _Stride, _window


trait ArrayBinding(Movable, Deinitable, Sized):
    """The native representation retained by a lazy array expression.

    Use this bound for the inputs of a generic job. Its associated types
    retain the exact stages and storage origins through each transformation.
    A binding must support independent, repeatable reads. All transformations
    consume their inputs and must neither read elements nor submit work.
    """
    comptime Element: Movable & Deinitable
    comptime _Source: AnyType
    comptime Sliced: ArrayBinding
    comptime Mapped[F: Unary]: ArrayBinding
    comptime Zipped[R: ArrayBinding, F: Binary]: ArrayBinding
    comptime Selected[P: Unary & Copyable, F: Unary & Copyable]: Movable & Deinitable

    @staticmethod
    def _domain(length: Int, start: Int, stop: Int, step: Int) raises -> _Stride:
        return _window(length, start, stop, step)

    def slice(deinit self, start: Int, stop: Int, step: Int = 1) raises -> Self.Sliced:
        """Retain the positions in a checked half-open interval.

        Args:
            start: First position to include.
            stop: Exclusive upper bound.
            step: Positive distance between positions.

        Returns:
            The restricted binding with the original origins.

        Raises:
            Error: Invalid bounds, stride or native index range.
        """
        ...

    # Specialization reveals associated element types. Mojo 1.3 traits
    # cannot express where clauses on these methods, so each implementation
    # asserts the same contract before adapting its native signature.
    def _map[F: Unary](deinit self, var stage: F) -> Self.Mapped[F]:
        ...

    def _zip_with[R: ArrayBinding, F: Binary](
        deinit self, var other: R, var stage: F,
    ) -> Self.Zipped[R, F]:
        ...

    def _select[P: Unary & Copyable, F: Unary & Copyable](
        deinit self, var predicate: P, var projection: F,
    ) -> Self.Selected[P, F]:
        ...


comptime _MapStage[B: ArrayBinding, F: Unary] = B.Element == F.Arg and F.Error == Never
comptime _ZipStage[L: ArrayBinding, R: ArrayBinding, F: Binary] = (
    L.Element == F.First and R.Element == F.Second and F.Error == Never
)
comptime _SelectionStages[B: ArrayBinding, P: Unary, F: Unary] = (
    B.Element == P.Arg and _ValidGuard[P, F]
)


@fieldwise_init
struct Expression[B: ArrayBinding](_StaticMaps, Sized):
    """A lazy job over a borrowed span or a MAX tensor.

    Wrap an existing binding with `Expression(indexed(span))` or
    `Expression(resident(source))`. Each step consumes its inputs. The job owns
    its stages and retains all borrows. Keep the backing storage live and
    immutable through the last use, including queued work.

    Stages must be pure, repeatable, shared and non-raising. Each argument
    must exactly match its input element type. Reads may be skipped or
    repeated. Construction takes constant work per step and performs no
    element reads, allocation of results, submission, transfer or wait.

    Parameters:
        B: The inferred binding, including the native storage origins.
    """
    var _binding: Self.B

    def __len__(self) -> Int:
        return len(self._binding)

    def into_binding(deinit self) -> Self.B:
        """Move the dense expression to its native consumer.

        Returns:
            The binding with all stages and borrows intact.
        """
        return self._binding^

    def slice(deinit self, start: Int, stop: Int, step: Int = 1) raises -> Expression[Self.B.Sliced]:
        """Restrict the domain without visiting its elements.

        Args:
            start: First position to include.
            stop: Exclusive upper bound.
            step: Positive distance between positions.

        Returns:
            A possibly empty expression over the selected positions.

        Raises:
            Error: Invalid bounds, stride or native index range.
        """
        return Expression(self._binding^.slice(start, stop, step))

    comptime _Mapped[F: Unary & Copyable] = Expression[Self.B.Mapped[F]]

    def _static_map[F: Unary & Copyable](deinit self, var op: F) -> Self._Mapped[F]:
        return self^.map(op^)

    def map[F: Unary](deinit self, var stage: F) -> Expression[Self.B.Mapped[F]]:
        """Apply an independent operation to each requested value.

        Parameters:
            F: A total shared unary callable.

        Args:
            stage: The owned operation.

        Returns:
            A lazy expression with the same length and the new element type.
        """
        return Expression(self._binding^._map(stage^))

    # Keep the native right operand and its origin in the signature.
    def zip_with[
        A: Movable & Deinitable, Z: Movable & Deinitable, Y: Movable & Deinitable,
        R: ArrayBinding, //, f: def(var A, var Z) thin -> Y,
    ](deinit self, var other: Expression[R]) -> Expression[Self.B.Zipped[R, type_of(_stage[f]())]]:
        """Combine corresponding positions with a static binary function.

        Parameters:
            A: Element type on the left.
            Z: Element type on the right.
            Y: Type produced for each pair.
            R: The right array binding.
            f: A plain function that takes the left element first.

        Args:
            other: The right operand, consumed into the expression.

        Returns:
            A lazy expression that applies `f` at each matching index.
        """
        return self^.zip_with(other^, _stage[f]())

    def zip_with[R: ArrayBinding, F: Binary](
        deinit self, var other: Expression[R], var stage: F,
    ) -> Expression[Self.B.Zipped[R, F]]:
        """Combine corresponding elements through the shorter length.

        Parameters:
            R: A second compatible binding.
            F: A total shared binary callable.

        Args:
            other: The right input, consumed with this one.
            stage: The owned operation on left and right values.

        Returns:
            A lazy expression retaining both borrows.
        """
        return Expression(self._binding^._zip_with(other^.into_binding(), stage^))

    def select[P: Unary & Copyable, F: Unary & Copyable](
        deinit self, var predicate: P, var projection: F,
    ) -> Self.B.Selected[P, F]:
        """Retain a guarded projection over native scalar inputs.

        Parameters:
            P: A total Boolean predicate.
            F: A shared projection returning a native scalar.

        Args:
            predicate: The owned test, defined even on SIMD padding.
            projection: The owned operation, defined on matches.

        Returns:
            A reusable selection with the binding's native completion contract.
        """
        return self._binding^._select(predicate^, projection^)
