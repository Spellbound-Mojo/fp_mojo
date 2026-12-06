"""Compile-only Mojo 1.3 origin-checking probe; never execute this program.

The pinned nightly accepts both O0 and O3. Removing `raises` from escape or
materializing the taken value in a local first restores the origin diagnostic.
This probe has no FP Mojo dependency. The maintained queue rejection remains
a failing qualification check until the invalid direct return is rejected.
"""

def escape[o: ImmOrigin](ref[o] owner: List[Int]) raises -> Span[Int, ImmUntrackedOrigin]:
    var value = Optional(Span(owner))
    return value.take()


def main() raises:
    var owner = List[Int]([13, 17])
    var escaped = escape(owner)
    _ = owner^
    print(escaped[0])
