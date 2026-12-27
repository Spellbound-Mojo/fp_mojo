"""Build typed indexed expressions and adapt them to the shared host executor."""

from fp._internal.native_collections import _TrivialArrayElement
from fp.callables.protocols import Binary, Unary
from fp.functions.tupled import Tupled, tupled
from fp.iteration._cpu_selection import _CPU, _cpu
from fp.iteration._queries import _Query
from fp.iteration._selection import _Guarded, _SelectionRule, _guarded
from fp.iteration._selection_views import _select
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._views import (
    _Reindexed, _Stride, _UnaryMap, _ZipView, _map_independent, _pair_fields, _slice,
)


@fieldwise_init
struct Selection[V: _IndexedView, R: _SelectionRule](Movable):
    """A reusable guarded query over stable borrowed inputs.

    Parameters:
        V: The inferred expression type.
        R: The inferred predicate and projection rule.
    """
    var _query: _Query[_CPU[Self.V, Self.R]]

    def count(self) -> Int:
        """Count matches without invoking the projection.

        Returns:
            The number of positions where the predicate holds.
        """
        return self._query.count()

    def compact(self, mut output: List[Scalar[Self.R.Output]]) raises -> Int:
        """Write matching projections in input order and preserve the suffix.

        Args:
            output: A disjoint list with room for every input position.

        Returns:
            The number of valid output elements starting at zero.

        Raises:
            Error: The list is too short. Validation precedes all writes.
        """
        return self._query.compact(output)


comptime _Pairs[V: _IndexedView, W: _IndexedView] = _ZipView[
    V, W, Tuple[V.Element, W.Element], _pair_fields[V.Element, W.Element],
]


@fieldwise_init
struct Indexed[V: _IndexedView](Movable, Sized):
    """An expression with stable length and independent reads.

    Transformations consume the expression and retain its borrows. Callbacks
    must be pure, repeatable and defined at every position where they run.
    Evaluation can skip or repeat reads. Keep borrowed data stable until the
    last read.

    Parameters:
        V: The inferred representation of the expression.
    """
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

    def select[P: Unary & Copyable, F: Unary & Copyable](
        deinit self, var predicate: P, var projection: F,
    ) -> Selection[Self.V, _Guarded[P, F]] where (
        Self.V.Element == P.Arg and P.Arg == F.Arg and P.Out == Bool
        and P.Error == Never and F.Error == Never
    ):
        """Guard a scalar projection on 8-, 16- or 32-bit integer inputs.

        Parameters:
            P: A shared predicate returning Bool.
            F: A shared projection returning a native scalar.

        Args:
            predicate: A total test, including on SIMD padding.
            projection: An operation defined on matches. It may be partial elsewhere.

        Returns:
            A reusable query that borrows the original storage.
        """
        comptime R = _Guarded[P, F]
        comptime assert Self.V.Element == Scalar[R.Input]
        var positions = _select(self._view^, _guarded(predicate^, projection^))
        return Selection[Self.V, R](_cpu(positions^))


def indexed[T: Copyable & Deinitable, o: ImmOrigin](
    items: Span[T, o],
) -> Indexed[_SpanView[T, o]] where _TrivialArrayElement[T]:
    """Borrow stable contiguous storage for independent reads.

    Parameters:
        T: An element with trivial copy and destruction.
        o: The native span origin retained by the expression.

    Args:
        items: A span whose elements stay unchanged throughout evaluation.

    Returns:
        A lazy expression over all positions, including an empty domain.
    """
    return Indexed(_SpanView(items))
