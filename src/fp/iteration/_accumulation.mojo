"""Accumulator contracts and shared policies, independent of traversal."""

trait _LiveAccumulator:
    """The payload of a loop and whether a branch needs another input."""
    comptime Acc: Movable & Deinitable
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        ...


trait _Accumulate(_LiveAccumulator):
    """How a traversal loop folds produced payloads into its accumulator.

    `live` tells the loop whether pulling further elements can still change the
    accumulator. `combine` must return an accumulator that is no longer live
    unchanged.
    """
    comptime Item: Movable & Deinitable
    comptime Error: Movable & Deinitable = Never
    @staticmethod
    def start() raises Self.Error -> Self.Acc:
        ...
    @staticmethod
    def combine(var acc: Self.Acc, var item: Self.Item) raises Self.Error -> Self.Acc:
        ...


struct _CountAccepted(_Accumulate):
    comptime Acc = Int
    comptime Item = Bool
    @staticmethod
    def start() -> Int: return 0
    @staticmethod
    def live(ref acc: Int) -> Bool: return True
    @staticmethod
    def combine(var acc: Int, var item: Bool) -> Int: return acc + Int(item)
