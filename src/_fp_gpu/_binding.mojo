"""Validated launch operands for existing independently readable views."""

from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.builtin.rebind import downcast
from std.memory import ImmPointer, MutOpaquePointer
from layout import ImmTileTensor, TensorLayout
from fp.iteration._sources import _IndexedView


comptime _DeviceValue[T: AnyType] = (
    downcast[T, DevicePassable].device_type
    if conforms_to(T, DevicePassable) else T
)


struct _LaunchPair[A: AnyType, B: AnyType](
    Deinitable where conforms_to(A, Deinitable) and conforms_to(B, Deinitable),
    Movable where conforms_to(A, Movable) and conforms_to(B, Movable),
    Copyable where conforms_to(A, Copyable) and conforms_to(B, Copyable),
    DevicePassable where conforms_to(A, DevicePassable) and conforms_to(B, DevicePassable),
):
    """A native launch-ABI adapter; Mojo 1.3 Tuple is not DevicePassable.

    Only pairs of encodable host operands can cross the launch boundary.
    Their device fields retain the exact native representations. Conditional
    conformance also lets a leaf device representation remain an ordinary
    value when it is not itself a host-side DevicePassable descriptor.
    """
    comptime device_type = _LaunchPair[_DeviceValue[Self.A], _DeviceValue[Self.B]]
    var first: Self.A
    var second: Self.B

    def __init__(out self, var first: Self.A, var second: Self.B) where (
        conforms_to(Self.A, Movable) and conforms_to(Self.B, Movable)
    ):
        # Unlike an unconditional fieldwise initializer, this boundary does
        # not require arbitrary native device representations to be movable.
        self.first = first^
        self.second = second^

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        # Field offsets, alignment and tensor encoding belong to Mojo/MAX.
        encoder.encode_fields[Self.device_type](self, target)


@fieldwise_init
struct _LaunchRef[T: DevicePassable & Copyable & Deinitable, origin: ImmOrigin](
    Copyable, DevicePassable,
):
    """Borrow a host operand while MAX synchronously encodes its native value.

    Aggregating operands must not add user-visible copies or destruction.
    The scoped host pointer is never sent to the device: encoding delegates
    to the referenced operand, and its native device_type is unchanged.
    """
    comptime device_type = Self.T.device_type
    var value: ImmPointer[Self.T, Self.origin]

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        self.value[]._to_device_type(encoder, target)


trait _DeviceBinding:
    """Construct a device view from native operands after host validation.

    The caller retains every referenced owner, keeps inputs read-only and
    disjoint from written storage, and waits for completion before releasing
    or modifying them. The operands describe storage; they do not own it.

    Validation must establish the active domain and every source-specific
    precondition, including valid gather positions. Constructing the view is
    pure and non-raising, and each valid read has _IndexedView's laws.
    """
    comptime Args: DevicePassable & Copyable & Deinitable
    # MAX owns this conversion, including tensor origins. Do not reinterpret
    # host descriptors as kernel operands or erase their native representation.
    comptime DeviceArgs = _DeviceValue[Self.Args]
    comptime View: _IndexedView

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        ...

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        ...


def _require_extent(n: Int, capacity: Int) raises:
    # Preserve Workspace's existing input/capacity diagnostic at native
    # buffer and tensor boundaries, with one implementation of the check.
    if n < 0 or n > capacity:
        raise Error("device selection exceeds input or workspace capacity")


@fieldwise_init
struct _TensorView[dtype: DType, L: TensorLayout, origin: ImmOrigin](_IndexedView, Copyable):
    """A borrowed device tensor read through the existing independent contract."""
    comptime Element = Scalar[Self.dtype]
    comptime Tensor = ImmTileTensor[Self.dtype, Self.L, Self.origin]
    var tensor: Self.Tensor
    var count: Int

    def __len__(self) -> Int:
        return self.count

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        comptime assert Self.Tensor.flat_rank == 1
        comptime assert Self.Tensor.ElementType == Self.Element
        return rebind[Self.Element](self.tensor[index])


struct _TensorBinding[dtype: DType, L: TensorLayout, origin: ImmOrigin](_DeviceBinding):
    comptime Args = ImmTileTensor[Self.dtype, Self.L, Self.origin]
    comptime View = _TensorView[Self.dtype, Self.L, Self.DeviceArgs.origin]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        comptime assert args.flat_rank == 1
        _require_extent(n, Int(args.dim[0]()))

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(args.copy(), Int(n))
