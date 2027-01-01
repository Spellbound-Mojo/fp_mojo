# error: hides fp.adt.indirect.Owned
"""`Owned[T]` rejects an inline `Result` whose payload hides `Owned[T]` inside a `Dict`."""
from fp.adt import Owned
from fp.data import Err, Result


@fieldwise_init
struct OuterBadRes(Movable):
    var res: Result[Dict[Int, Owned[OuterBadRes]], Int]


def main():
    var x = Owned(OuterBadRes(Err(0)))
    _ = x^
