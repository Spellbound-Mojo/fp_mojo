# error: Owned: field wrapped of PlainOwner hides
"""`Owned.__init__` rejects a plain struct hiding `Owned[Self]` inside a wrapper at construction time."""
from fp.adt import Owned


@fieldwise_init
struct HiddenBox(Movable):
    var child: Owned[PlainOwner]


@fieldwise_init
struct PlainOwner(Movable):
    var wrapped: Optional[HiddenBox]


def main():
    var x = Owned(PlainOwner(None))
    _ = x^
