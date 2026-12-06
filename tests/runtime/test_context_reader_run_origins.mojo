from context_reader_run_support import Produce, Once, Length, Continue
from fp.effects import Reader, run
from fp.algebra import OptionalFamily, traverse
from std.testing import assert_equal

def check[a: ImmOrigin](ref[a] first: Int) raises:
    comptime I = Reader[Int]
    comptime F = Produce[a]
    comptime Collected = I.Collected[List[Int], F]
    comptime assert I.CollectCompatible[List[Int], F]
    comptime assert not I.CollectCompatible[List[Int], Once]
    comptime assert I.RunCompatible[Collected, a]
    comptime assert I.RunCompatible[I.Mapped[Collected, Length], a]
    comptime assert I.RunCompatible[I.Bound[Collected, Continue], a]
    # The single-value Optional source consumes its producer once and never
    # uses the collection hook, so its existing consuming API stays available.
    var single = traverse[I, OptionalFamily](Optional(7), Once())
    assert_equal(run[I](single^, first).value(), 7)
    for value in [-1, 1]:
        var caught = False
        try:
            _ = run[I](I.collect(F(Pointer(to=first)), List[Int]([value])), first)
        except error:
            comptime assert type_of(error) == Pointer[Int, a]
            caught = error == Pointer(to=first)
        assert_equal(caught, True)

# Distinct-origin calls are rejected by context_reader_run_* fixtures.
# Mojo 1.3 does not prove a negated origin-equality constraint here.

def main() raises:
    var first = 1
    check(first)
