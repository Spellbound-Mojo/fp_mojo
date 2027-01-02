"""Build typed indexed expressions and adapt them to the shared host executor."""

from std.builtin.rebind import downcast, rebind_var
from ._expression import ArrayBinding, _MapStage, _ZipStage, _SelectionStages
from fp._internal.native_collections import _TrivialArrayElement
from fp.callables.protocols import Binary, Unary
from ._stages import _StaticMaps, _StaticFilters, _Pass, _GuardChain, stage as _stage
from fp.functions.tupled import Tupled, tupled
from fp.iteration._cpu_selection import _CPU
from fp.iteration._selection import _Guarded, _guarded
from fp.iteration._selection_views import _Selection, _select
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._views import (
    _Reindexed, _Stride, _UnaryMap, _ZipView, _map_independent, _pair_fields, _slice,
)


@fieldwise_init
struct Selection[V: _IndexedView, P: Unary & Copyable, F: Unary & Copyable](_GuardChain):
    """A reusable guarded query over stable borrowed inputs.

    Examples:
        ```mojo
        var deltas = left^.zip_with[difference](indexed(offsets))
        var query = deltas^.filter[positive]().map[quotient]()
        var output = List[Int64](length=4, fill=-1)
        print(query.count())
        var written = query.compact(output)
        ```

    See also:
        `docs/examples/indexed_arrays.mojo`

    Parameters:
        V: The inferred expression type.
        P: The predicate on the original element.
        F: The projection evaluated only on matches.
    """
    comptime R = _Guarded[Self.P, Self.F]
    comptime _Base = Self.V
    comptime _Test = Self.P
    comptime _Project = Self.F
    comptime _With[Q: Unary & Copyable, G: Unary & Copyable, Y: Movable & Deinitable] = Selection[Self.V, Q, G]
    var _positions: _Selection[Self.V, Self.R]

    def _parts(deinit self) -> Tuple[Self.V, Self.P, Self.F]:
        # Move the underlying stages out of their lane adapters. The view
        # can own a move-only callback and must keep its original borrow.
        var (source, rule) = self._positions^._parts()
        var (test, project) = rule^._parts()
        return (source^, test^._take(), project^._take())

    @staticmethod
    def _build[Q: Unary & Copyable, G: Unary & Copyable](
        var parent: Self.V, var predicate: Q, var projection: G,
    ) -> Self._With[Q, G, G.Out]:
        comptime assert _SelectionStages[Indexed[Self.V], Q, G], "select requires matching non-raising stages"
        comptime assert Self.V.Element == Scalar[_Guarded[Q, G].Input]
        return Selection[Self.V, Q, G](_select(parent^, _guarded(predicate^, projection^)))

    def count(self) -> Int:
        """Count matches without invoking the projection.

        Returns:
            The number of positions where the predicate holds.
        """
        return _CPU[Self.V, Self.R]._count(self._positions)

    def compact(self, mut output: List[Scalar[Self.R.Output]]) raises -> Int:
        """Write matching projections in input order and preserve the suffix.

        Args:
            output: A disjoint list with room for every input position.

        Returns:
            The number of valid output elements starting at zero.

        Raises:
            Error: The list is too short. Validation precedes all writes.
        """
        return _CPU[Self.V, Self.R]._compact(self._positions, Span(output))


comptime _Pairs[V: _IndexedView, W: _IndexedView] = _ZipView[
    V, W, Tuple[V.Element, W.Element], _pair_fields[V.Element, W.Element],
]


@fieldwise_init
struct Indexed[V: _IndexedView](ArrayBinding, _StaticMaps, _StaticFilters, Copyable where conforms_to(V, Copyable)):
    """An expression with stable length and independent reads.

    Transformations consume the expression and retain its borrows. Callbacks
    must be pure, repeatable and defined at every position where they run.
    Evaluation can skip or repeat reads. Keep borrowed data stable until the
    last read.

    Examples:
        ```mojo
        var values: List[Int16] = [99, 6, 0, 4, 3, 7]
        var offsets: List[Int32] = [1, 0, 2, 4]
        var left = indexed(values).slice(1, 6).map[widen]()
        var deltas = left^.zip_with[difference](indexed(offsets))
        ```

    See also:
        `docs/examples/indexed_arrays.mojo`

    Parameters:
        V: The inferred representation of the expression.
    """
    comptime _Source = Self.V
    comptime Element = Self.V.Element
    comptime Sliced = Indexed[_Reindexed[Self.V, _Stride]]
    comptime Mapped[F: Unary] = Indexed[_UnaryMap[Self.V, F]]
    comptime Zipped[R: ArrayBinding, F: Binary] = Indexed[_UnaryMap[
        _Pairs[Self.V, downcast[R._Source, _IndexedView]], Tupled[F]
    ]]
    comptime Selected[P: Unary & Copyable, F: Unary & Copyable] = Selection[Self.V, P, F]
    var _view: Self.V

    def __len__(self) -> Int:
        return len(self._view)

    def _into_view(deinit self) -> Self.V:
        return self._view^

    def at(self, index: Int) -> Optional[Self.V.Element]:
        """Evaluate a single position.

        Args:
            index: A zero-based position.

        Returns:
            The computed value, or None outside the expression.
        """
        return self._view.at(index)

    def slice(deinit self, start: Int, stop: Int, step: Int = 1) raises -> Indexed[
        _Reindexed[Self.V, _Stride]
    ]:
        """Restrict this expression to a half-open interval.

        Args:
            start: The first position to include.
            stop: The exclusive upper bound.
            step: The positive distance between positions.

        Returns:
            A lazy view retaining the original borrow.

        Raises:
            Error: Bounds are reversed or outside the source, or step is nonpositive.
        """
        return Indexed(_slice(self._view^, start, stop, step))

    comptime _Mapped[F: Unary & Copyable] = Self.Mapped[F]

    def _static_map[F: Unary & Copyable](deinit self, var op: F) -> Self._Mapped[F]:
        return self^._map(op^)

    def map[F: Unary](deinit self, var stage: F) -> Indexed[_UnaryMap[Self.V, F]] where (
        Self.V.Element == F.Arg and F.Error == Never
    ):
        """Apply an independent shared stage to each requested value.

        Parameters:
            F: A non-raising unary callable with the exact input type.

        Args:
            stage: The owned transformation. Wrap a native function with `as_unary`.

        Returns:
            A lazy expression with the stage's output type.
        """
        return Indexed(_map_independent(self._view^, stage^))

    # Keep the native right operand and its origin in the signature.
    def zip_with[
        A: Movable & Deinitable, B: Movable & Deinitable, Y: Movable & Deinitable,
        W: _IndexedView, //, f: def(var A, var B) thin -> Y,
    ](deinit self, var other: Indexed[W]) -> Self.Zipped[Indexed[W], type_of(_stage[f]())]:
        """Combine corresponding positions with a static binary function.

        Parameters:
            A: Element type on the left.
            B: Element type on the right.
            Y: Type produced for each pair.
            W: The right borrowed view.
            f: A plain function that takes the left element first.

        Args:
            other: The right operand, consumed into the expression.

        Returns:
            A lazy expression that applies `f` at each matching index.
        """
        return self^._zip_with(other^, _stage[f]())

    def zip_with[W: _IndexedView, F: Binary](
        deinit self, var other: Indexed[W], var stage: F,
    ) -> Indexed[_UnaryMap[_Pairs[Self.V, W], Tupled[F]]] where (
        Self.V.Element == F.First and W.Element == F.Second and F.Error == Never
    ):
        """Transform corresponding positions up to the shorter length.

        Parameters:
            W: The other expression's inferred representation.
            F: A non-raising shared binary callable.

        Args:
            other: The second expression, consumed with this one.
            stage: The independent operation. Use `as_binary` for a native function.

        Returns:
            An expression retaining the borrows of both inputs.
        """
        var pairs = _Pairs[Self.V, W](self._view^, other^._into_view())
        # Restate the tuple equality across the two associated type aliases.
        comptime assert _Pairs[Self.V, W].Element == Tupled[F].Arg
        comptime assert Tupled[F].Error == Never
        return Indexed(_UnaryMap[_Pairs[Self.V, W], Tupled[F]](pairs^, tupled(stage^)))

    comptime _Filtered[P: Unary & Copyable] = Self.Selected[P, _Pass[P.Arg]]

    def filter[P: Unary & Copyable](deinit self, var predicate: P) -> Self._Filtered[P]:
        """Keep matching positions in input order, without reading them.

        Parameters:
            P: A shared non-raising Boolean predicate.

        Args:
            predicate: A total test, including on SIMD padding.

        Returns:
            A borrowed selection. A later map may be partial on rejected inputs.
        """
        return self^._select(predicate^, _Pass[P.Arg]())

    def _map[F: Unary](deinit self, var stage: F) -> Self.Mapped[F]:
        comptime assert _MapStage[Self, F], "map requires a matching non-raising stage"
        return self^.map(stage^)

    def _zip_with[R: ArrayBinding, F: Binary](
        deinit self, var other: R, var stage: F,
    ) -> Self.Zipped[R, F]:
        comptime assert _ZipStage[Self, R, F], "zip_with requires a matching non-raising stage"
        # The generic right operand retains the exact view and its origin.
        comptime W = downcast[R._Source, _IndexedView]
        comptime assert R == Indexed[W] and W.Element == F.Second
        return self^.zip_with(rebind_var[Indexed[W]](other^), stage^)

    def _select[P: Unary & Copyable, F: Unary & Copyable](
        deinit self, var predicate: P, var projection: F,
    ) -> Self.Selected[P, F]:
        return Self.Selected[P, F]._build(self._view^, predicate^, projection^)


def _borrow[T: Copyable & Deinitable, o: ImmOrigin](
    items: Span[T, o],
) -> Indexed[_SpanView[T, o]] where _TrivialArrayElement[T]:
    return Indexed(_SpanView(items))
