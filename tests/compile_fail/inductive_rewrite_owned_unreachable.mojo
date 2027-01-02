# error: fp.rewrite: clause 2 is never selected
"""A consuming rule shadows later rules for its constructor, even across another case."""
import fp
from fp.adt import OwnedNode
from fp.data import Err, Ok, Result


comptime Tree = OwnedNode[Result[Int, Int].Of]


def main():
    var node = Tree(Ok(1))
    _ = fp.rewrite(
        node^,
        lambda (var x: Ok[Int]) -> Tree: Tree(x^),
        lambda (var e: Err[Int]) -> Tree: Tree(e^),
        lambda (var x: Ok[Int]) -> Tree: Tree(x^),
    )
