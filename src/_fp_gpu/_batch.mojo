"""Single-axis mapping over independently readable device bindings."""

from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import MutOpaquePointer
from std.utils.coord import Coord
from layout.layout import Layout
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Reindexed, _ZipView, _pair_fields, _window
from ._binding import _DeviceBinding, _LaunchPair


@fieldwise_init
struct _LayoutPositions(_IndexedView, Copyable):
    """Use a native layout to address a borrowed logical domain."""
    comptime Element = Int
    comptime L = type_of(Layout(Coord(Int(1), Int(1)), Coord(Int(1), Int(1))))
    var count: Int
    var layout: Self.L

    def __len__(self) -> Int:
        return self.count

    @inline(.always)
    def _read(self, index: Int) -> Int:
        return Int(self.layout(index))


struct _Broadcast[B: _DeviceBinding, each: Bool](_DeviceBinding):
    """Repeat a logical source or each of its positions, without a copy."""
    comptime Direct = Self.B.Direct
    comptime Args = _LaunchPair[Self.B.Args, SIMD[DType.int32, 2]]
    comptime DeviceArgs = _LaunchPair[Self.B.DeviceArgs, SIMD[DType.int32, 2]]
    comptime View = _Reindexed[Self.B.View, _LayoutPositions]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        var size = Int(args.second[0])
        var times = Int(args.second[1])
        if size < 0 or times < 0 or n < 0 or n > size * times:
            raise Error("invalid broadcast extent")
        Self.B.validate(args.first, size)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        var size = args.second[0]
        var times = Int(args.second[1])
        # MAX decomposes a scalar coordinate with its first axis fastest.
        # The zero-stride dimension describes broadcasting without storage.
        var shape = Coord(times, Int(size)) if Self.each else Coord(Int(size), times)
        var stride = Coord(0, 1) if Self.each else Coord(1, 0)
        var positions = _LayoutPositions(Int(n), Layout(shape, stride))
        return Self.View(Self.B.bind(args.first, size), positions^)


@fieldwise_init
struct _Axis(TrivialRegisterPassable, DevicePassable):
    """A positive-stride slice in the source's logical coordinates."""
    comptime device_type = Self
    var start: Int32
    var stop: Int32
    var step: Int32

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        encoder.encode_fields[Self.device_type](self, target)


struct _OnAxis[B: _DeviceBinding, exact: Bool = True](_DeviceBinding):
    """Map a slice of a validated source prefix. No launch or data copy."""
    comptime Direct = Self.B.Direct
    comptime Args = _LaunchPair[Self.B.Args, _Axis]
    comptime DeviceArgs = _LaunchPair[Self.B.DeviceArgs, _Axis]
    comptime View = Self.B.SlicedView

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        ref axis = args.second
        var stop = Int(axis.stop)
        # Check the slice on a logical domain. Only the source knows how
        # to validate the corresponding physical storage and its lifetime.
        var domain = _window(stop, Int(axis.start), stop, Int(axis.step))
        if n < 0 or len(domain) < n or (Self.exact and len(domain) != n):
            raise Error("mapped axes must have the batch length")
        Self.B.validate(args.first, stop)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        ref axis = args.second
        # A zip may consume only a prefix of a lazy slice. Explicit batch
        # axes still require equal lengths at validation.
        return Self.B.bind_slice(args.first, n, axis.start, axis.stop, axis.step)


struct _ZipBinding[
    L: _DeviceBinding, R: _DeviceBinding, T: Movable & Deinitable,
    apply: def(var L.View.Element, var R.View.Element) thin -> T,
](_DeviceBinding):
    """Read two independently validated inputs at the same logical position."""
    comptime Direct = Self.L.Direct and Self.R.Direct
    comptime Args = _LaunchPair[Self.L.Args, Self.R.Args]
    comptime DeviceArgs = _LaunchPair[Self.L.DeviceArgs, Self.R.DeviceArgs]
    comptime View = _ZipView[Self.L.View, Self.R.View, Self.T, Self.apply]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        # Both sides must prove the same extent before the ordinary zip
        # sees either of them. Zip itself still stops at the shorter input.
        Self.L.validate(args.first, n)
        Self.R.validate(args.second, n)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(Self.L.bind(args.first, n), Self.R.bind(args.second, n))


comptime _ProductBinding[L: _DeviceBinding, R: _DeviceBinding] = _ZipBinding[
    L, R, Tuple[L.View.Element, R.View.Element], _pair_fields[L.View.Element, R.View.Element],
]
