"""Single-axis mapping over independently readable device bindings."""

from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import MutOpaquePointer
from std.sys.info import size_of
from fp.iteration._views import _Reindexed, _Stride, _ZipView, _slice, _slice_unchecked
from ._binding import _DeviceBinding, _LaunchPair


@fieldwise_init
struct _Axis(Copyable, DevicePassable):
    """A positive-stride slice in the source's logical coordinates."""
    comptime device_type = Self
    var start: Int32
    var stop: Int32
    var step: Int32

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        encoder.encode_fields[Self.device_type](self, target)


struct _OnAxis[B: _DeviceBinding](_DeviceBinding):
    """Map a slice of a validated source prefix. No launch or data copy."""
    comptime Args = _LaunchPair[Self.B.Args, _Axis]
    comptime DeviceArgs = _LaunchPair[Self.B.DeviceArgs, _Axis]
    comptime View = _Reindexed[Self.B.View, _Stride]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        ref axis = args.second
        var stop = Int(axis.stop)
        # Check the slice on a logical domain. Only the source knows how
        # to validate the corresponding physical storage and its lifetime.
        var domain = _slice(_Stride(0, stop, 1), Int(axis.start), stop, Int(axis.step))
        if len(domain) != n:
            raise Error("mapped axes must have the batch length")
        Self.B.validate(args.first, stop)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        ref axis = args.second
        return _slice_unchecked(
            Self.B.bind(args.first, axis.stop), Int(axis.start), Int(axis.stop), Int(axis.step),
        )


struct _BatchPair[
    L: _DeviceBinding, R: _DeviceBinding, T: Movable & Deinitable,
    apply: def(var L.View.Element, var R.View.Element) thin -> T,
](_DeviceBinding):
    """Pair two mapped inputs. Use _MappedBinding for a shared operand."""
    comptime Args = _LaunchPair[_OnAxis[Self.L].Args, _OnAxis[Self.R].Args]
    comptime DeviceArgs = _LaunchPair[_OnAxis[Self.L].DeviceArgs, _OnAxis[Self.R].DeviceArgs]
    comptime View = _ZipView[_OnAxis[Self.L].View, _OnAxis[Self.R].View, Self.T, Self.apply]

    @staticmethod
    def fields[interleaved: Bool](
        var left: Self.L.Args, var right: Self.R.Args, n: Int, start: Int = 0,
    ) raises -> Self.Args:
        """Reconstruct dense two-field records with the existing pair view.

        For packed records supply two typed, aligned views of the same
        unpadded storage. Otherwise supply two columns. Start is measured
        in storage elements from the beginning of a complete record array.
        Both inputs are read-only and may alias. Extent checks stay with
        validate so the consumer still checks its requested batch length.
        """
        comptime if interleaved:
            comptime assert size_of[Self.L.View.Element]() == size_of[Self.R.View.Element](), (
                "packed fields require equal element widths"
            )
        comptime step = 2 if interleaved else 1
        if start < 0 or start % step != 0 or not 0 <= n <= (Int(Int32.max) - start) // step:
            raise Error("invalid record offset or count")
        var stop = Int32(start + n * step)
        var second = Int32(start + Int(interleaved and n > 0))
        return Self.Args(
            _OnAxis[Self.L].Args(left^, _Axis(Int32(start), stop, Int32(step))),
            _OnAxis[Self.R].Args(right^, _Axis(second, stop, Int32(step))),
        )

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        # Both sides must prove the same extent before the ordinary zip
        # sees either of them. Zip itself still stops at the shorter input.
        _OnAxis[Self.L].validate(args.first, n)
        _OnAxis[Self.R].validate(args.second, n)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(
            _OnAxis[Self.L].bind(args.first, n), _OnAxis[Self.R].bind(args.second, n),
        )
