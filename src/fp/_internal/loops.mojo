"""Counted traversal shared by functional loops, scans and indexed reductions."""


def _indexed[A: Movable & Deinitable, C: AnyType, E: Movable & Deinitable,
             step: def(var A, Int, C) raises E thin -> A,
             unroll: Int, static: Bool = False, lower_bound: Int = 0,
             upper_bound: Int = 0](lower: Int, upper: Int, context: C, var value: A
) raises E -> A:
    comptime assert unroll >= 0, "control: unroll must be nonnegative"
    comptime assert unroll != 0 or static, "control: full unrolling requires static bounds or static_length"
    comptime if unroll == 0:
        comptime for index in range(lower_bound, upper_bound):
            value = step(value^, index, context)
    else:
        var index = lower
        while index < upper:
            comptime for offset in range(unroll):
                if index < upper:
                    value = step(value^, index, context)
                    # index < upper <= Int.max proves this increment is safe.
                    index += 1
    return value^


@inline(.always)
def _each_index[E: Movable & Deinitable, F: def(Int) raises E](count: Int, visit: F) raises E:
    """A counted traversal whose only result is written to captured storage."""
    @inline(.always)
    def emit(var unit: NoneType, index: Int, action: F) raises E -> NoneType:
        action(index)
        return unit

    _ = _indexed[NoneType, F, E, emit, 1](0, count, visit, None)
