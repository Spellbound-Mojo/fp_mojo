"""Accumulator contracts and shared policies, independent of traversal."""

trait _LiveAccumulator:
    """The payload of a loop and whether a branch needs another input."""
    comptime Acc: Movable & Deinitable
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        """Test demand without effects. Once false it must stay false.

        Args:
            acc: Current state, borrowed for inspection.

        Returns:
            True if another input can still change the answer.
        """
        return True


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
    def combine(var acc: Int, var item: Bool) -> Int: return acc + Int(item)


struct _BoolLive[all_values: Bool](_LiveAccumulator):
    """Keep testing while every answer equals the empty result."""
    comptime Acc = Bool
    @staticmethod
    def start() -> Bool: return Self.all_values
    @staticmethod
    def live(ref acc: Bool) -> Bool: return acc == Self.all_values


struct _RetainOptional[T: Movable & Deinitable, stop_on_present: Bool](_Accumulate):
    """Retain the latest projection. Search stops at the first present value."""
    comptime Acc = Optional[Self.T]
    comptime Item = Self.Acc
    @staticmethod
    def start() -> Self.Acc:
        return None
    @staticmethod
    def live(ref acc: Self.Acc) -> Bool:
        return not Self.stop_on_present or not acc
    @staticmethod
    def combine(var acc: Self.Acc, var item: Self.Item) -> Self.Acc:
        if not Self.live(acc):
            return acc^
        return item^


comptime _FirstPresent[T: Movable & Deinitable] = _RetainOptional[T, True]
