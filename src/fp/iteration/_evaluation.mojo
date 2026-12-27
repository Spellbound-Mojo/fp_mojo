"""Storage decisions for independently readable, repeatable computations."""


struct _Evaluation[uses: Int, expensive: Bool](Copyable):
    """A caller supplies the number of traversals and the cost classification.

    Cheap work can be recomputed. Staging expensive shared work requires
    exactly one slot per logical position, even for a sparse source layout.
    The choice is static so the direct path preserves the original view type.
    """
    comptime Store = Self.uses > 1 and Self.expensive
    var length: Int

    def __init__(out self, length: Int):
        comptime assert Self.uses > 0, "an indexed plan requires at least one use"
        debug_assert(length >= 0)
        self.length = length

    def required_space(self) -> Int:
        return self.length if Self.Store else 0

    def validate(self, capacity: Int) raises:
        if capacity < self.required_space():
            raise Error("shared indexed evaluation needs space for every position")
