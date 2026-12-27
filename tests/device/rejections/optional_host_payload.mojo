# error: DevicePassable
from std.memory import ArcPointer, ImmPointer
from _fp_gpu._binding import _LaunchRef


def main():
    var owned = Optional(ArcPointer(42))
    _ = _LaunchRef[type_of(owned), origin_of(owned)](ImmPointer(to=owned))
