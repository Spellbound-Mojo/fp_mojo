"""Result descriptions shared by synchronous and queued array consumers."""

from fp.algebra._parallel import ParallelMonoid

trait _Direct(Copyable, Deinitable):
    """A dense request without state, seeds or an algebra."""
    pass



@fieldwise_init
struct Count(_Direct):
    """Request just the number of matches, without evaluating any projection."""
    pass


@fieldwise_init
struct Compact(Copyable):
    """Request the stable prefix of guarded projections and its length."""
    pass


@fieldwise_init
struct Dense(_Direct):
    """Request one output per input position in the original order."""
    pass


@fieldwise_init
struct Reduction[P: ParallelMonoid](Copyable):
    """Request one nonempty ordered reduction.

    Parameters:
        P: Permission for adjacent regrouping of the supplied monoid.
    """
    pass


@fieldwise_init
struct Prefix[P: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](Copyable):
    """Request a prefix at each position and a total per equal-length row.

    Empty rows produce the identity. Suffixes preserve operand order.

    Parameters:
        P: Permission for adjacent regrouping of the supplied monoid.
        reverse: Traverse from the end of each row.
        exclusive: Emit before incorporating the current element.
    """
    var rows: Int


@fieldwise_init
struct Scan[
    C: Movable & Deinitable, X: Movable & Deinitable, Y: Movable & Deinitable,
    step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool = False,
](Copyable):
    """Request a sequential carry and emission per item in each row.

    Supply one seed per row at execution. Empty rows keep their seed.
    Emitted values retain their original positions in either direction.

    Parameters:
        C: Carry type.
        X: Input type.
        Y: Emitted type.
        step: Pure non-raising transition consuming the carry and input.
        reverse: Traverse from the end of each row.
    """
    var rows: Int


def _width(n: Int, rows: Int) raises -> Int:
    if rows < 1 or n % rows:
        raise Error("expected a positive number of equal-length rows")
    return n // rows


@inline(.always)
def _position[reverse: Bool](i: Int, n: Int) -> Int:
    return n - 1 - i if reverse else i
