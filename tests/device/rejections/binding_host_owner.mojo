# error: DevicePassable
from std.memory import ArcPointer, ImmPointer
from _fp_gpu._binding import _LaunchRef


def main():
    var host = ArcPointer(42)
    _ = _LaunchRef[ArcPointer[Int], origin_of(host)](ImmPointer(to=host))
