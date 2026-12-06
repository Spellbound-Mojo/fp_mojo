"""Compile-only origin-escape probe for Mojo 1.3.0.dev2026120405.

The generic identity retains T exactly, yet its direct return from a raising
caller is accepted with an unrelated origin at O0 and O3. Never execute this
program. Removing raises or binding the returned value locally rejects it.
"""


def identity[T: Movable & Deinitable](var item: T) -> T:
    return item^


def escape[o: ImmOrigin](ref[o] owner: List[Int]) raises -> Span[Int, ImmUntrackedOrigin]:
    return identity(Span(owner))


def main() raises:
    var owner = List[Int]([13, 17])
    var escaped = escape(owner)
    _ = owner^
    print(escaped[0])
