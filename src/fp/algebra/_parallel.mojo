"""Explicit permission to regroup adjacent segments of an existing monoid."""

from .protocols import Monoid


trait ParallelMonoid:
    """A law witness, not automatic admission for every Monoid.

    On the caller's admitted domain, empty and combine must be pure,
    repeatable and non-raising. Every ordered regrouping must be defined and
    produce the same native value. Validation must cover all intermediate
    results, not just the final result. No permutation is permitted.

    This adds no implementation of identity or combination. Unsupported
    algebras retain their ordinary ordered fold and native error type.
    Device executors additionally require device-compatible code and transport.
    """
    comptime Algebra: Monoid


comptime _ParallelMonoid = ParallelMonoid


@inline(.always)
def _check_parallel[P: _ParallelMonoid]():
    # Other laws are an explicit author obligation; the native error is a
    # mechanically checkable part of that permission.
    comptime assert P.Algebra.Error == Never, "parallel reduction requires non-raising algebra"
