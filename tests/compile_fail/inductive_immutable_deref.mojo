# error: expression must be mutable in assignment
"""A mutable `Indirect` or `Node` handle still projects immutably via `ChildHandle`/`SumView`."""
from fp.adt import Indirect


def main():
    var handle = Indirect(1)
    handle.deref() = 2
