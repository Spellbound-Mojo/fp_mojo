"""External consumer with a capture that keeps its native origin."""

from fp.iteration import Fold


@fieldwise_init
struct Observed[T: Movable & Deinitable, E: Movable & Deinitable, o: ImmOrigin](Fold):
    comptime Error = Self.E
    comptime Input = Self.T
    comptime Acc = Int
    var seed: Pointer[Int, Self.o]

    def start(mut self) raises Self.Error -> Int:
        return self.seed[]

    def step(mut self, var acc: Int, ref item: Self.T) raises Self.Error -> Int:
        return acc
