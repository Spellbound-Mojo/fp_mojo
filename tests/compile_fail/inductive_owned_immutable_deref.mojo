# error: expression must be mutable in assignment
"""A mutable `Owned` handle still projects immutably via `ChildHandle.deref`."""
from fp.adt import Owned


def main():
    var handle = Owned(1)
    handle.deref() = 2
