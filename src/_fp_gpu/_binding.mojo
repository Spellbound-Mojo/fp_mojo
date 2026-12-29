"""Validated launch operands for existing independently readable views."""

from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.builtin.rebind import downcast, rebind_var
from max.gpu.memory import AddressSpace
from std.sys.info import is_apple_gpu
from std.memory import ImmPointer, MutOpaquePointer
from max.gpu.host import DeviceBuffer, DeviceContext
from layout import ImmTileTensor, TensorLayout
from layout.layout import Layout
from layout.tensor_engine import DefaultEngine, TensorEngine
from std.utils.coord import CoordLike
from layout.coord import DynamicCoord
from nn.slice import slice_dim_as_view
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.iteration._sources import _IndexedView
from fp.iteration._views import _Pointwise, _Reindexed, _Stride, _apply_independent
from fp.callables.protocols import Unary


comptime _DeviceValue[T: AnyType] = (
    downcast[T, DevicePassable].device_type
    if conforms_to(T, DevicePassable) else T
)


struct _LaunchPair[A: AnyType, B: AnyType](
    Deinitable where conforms_to(A, Deinitable) and conforms_to(B, Deinitable),
    Movable where conforms_to(A, Movable) and conforms_to(B, Movable),
    RegisterPassable where conforms_to(A, RegisterPassable) and conforms_to(B, RegisterPassable),
    ImplicitlyCopyable where conforms_to(A, ImplicitlyCopyable) and conforms_to(B, ImplicitlyCopyable),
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
    # Opt in only for host descriptors that may be copied into a MAX value
    # closure unchanged. This includes every leaf of a composite binding.
    comptime Direct = False
    comptime SlicedView: _IndexedView = _Reindexed[Self.View, _Stride]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        ...

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        ...

    @staticmethod
    def bind_slice(args: Self.DeviceArgs, n: Int32, start: Int32, stop: Int32, step: Int32) -> Self.SlicedView:
        comptime V = _Reindexed[Self.View, _Stride]
        comptime assert Self.SlicedView == V
        return rebind_var[Self.SlicedView](V(Self.bind(args, stop), _Stride(Int(start), Int(n), Int(step))))


# MAX elementwise closures also require a register-passable value. Keep that
# ABI requirement separate from the semantic permission to copy operands.
comptime _ValueCapture[B: _DeviceBinding] = B.Direct and conforms_to(
    B.Args, ImplicitlyCopyable & RegisterPassable & Deinitable
)


# Native two-lane SIMD captures carry the same bits on both sides of
# MAX's launch boundary. Do not infer this from a custom device_type.
comptime _NativeCapture[T: AnyType] = (
    (_NativeScalar[T] or T == SIMD[_ScalarDType[T], 2]) if conforms_to(T, CoordLike) else False
)


struct _MapOperands[
    B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
    S: Movable & Deinitable, T: Movable & Deinitable,
    capture: def(A) thin -> S, apply: def(S, var B.View.Element) thin -> T,
](_DeviceBinding):
    """Retain descriptors by value when a lazy expression outlives its builder."""
    # A custom encoder can change the value even with device_type == Self.
    comptime Direct = Self.B.Direct and _NativeCapture[Self.A]
    comptime Args = _LaunchPair[Self.B.Args, Self.A]
    comptime DeviceArgs = _LaunchPair[Self.B.DeviceArgs, Self.A]
    comptime View = _Pointwise[Self.B.View, Self.T, Self.S, Self.apply]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        Self.B.validate(args.first, n)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(Self.B.bind(args.first, n), Self.capture(args.second))


struct _MappedBinding[
    B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
    S: Movable & Deinitable, T: Movable & Deinitable,
    capture: def(A) thin -> S, apply: def(S, var B.View.Element) thin -> T,
    source_origin: ImmOrigin, argument_origin: ImmOrigin,
](_DeviceBinding):
    """Bind one pure operation over a source, keeping both launch borrows scoped.

    The source owns extent and layout checks. The capture must be valid for
    every admitted operand without reading the source or changing its domain.
    Like _Pointwise, apply must be defined at every active position.
    """
    comptime Borrowed = _LaunchPair[
        _LaunchRef[Self.B.Args, Self.source_origin], _LaunchRef[Self.A, Self.argument_origin]
    ]
    # The shared host/device callback expects A. MAX verifies recursive
    # encoding at enqueue, including native descriptors with a distinct
    # device_type. Only the source consumes the encoded device view type.
    comptime Operation = _MapOperands[Self.B, Self.A, Self.S, Self.T, Self.capture, Self.apply]
    comptime Direct = Self.Operation.Direct
    comptime Args = Self.Operation.Args if Self.Direct else Self.Borrowed
    comptime DeviceArgs = Self.Operation.DeviceArgs
    comptime View = Self.Operation.View

    @staticmethod
    def operands(
        source: ImmPointer[Self.B.Args, Self.source_origin],
        argument: ImmPointer[Self.A, Self.argument_origin],
    ) -> Self.Args:
        comptime if Self.Direct:
            return rebind_var[Self.Args](Self.Operation.Args(source[].copy(), argument[].copy()))
        else:
            return rebind_var[Self.Args](Self.Borrowed(_LaunchRef(source), _LaunchRef(argument)))

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        comptime if Self.Direct:
            Self.Operation.validate(rebind[Self.Operation.Args](args), n)
        else:
            Self.B.validate(rebind[Self.Borrowed](args).first.value[], n)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.Operation.bind(args, n)


# Construct the independent stage from encoded operands inside the kernel.
# Its storage (including a Composition's tuple) never crosses the launch ABI.
comptime _BoundUnary[
    B: _DeviceBinding, A: DevicePassable & Copyable & Deinitable,
    F: Unary, capture: def(A) thin -> F,
    source_origin: ImmOrigin, argument_origin: ImmOrigin,
] = _MappedBinding[
    B, A, F, F.Out, capture, _apply_independent[B.View.Element, F],
    source_origin, argument_origin,
]


def _require_extent(n: Int, capacity: Int) raises:
    # Preserve Workspace's existing input/capacity diagnostic at native
    # buffer and tensor boundaries, with one implementation of the check.
    if n < 0 or n > capacity:
        raise Error("device selection exceeds input or workspace capacity")


# Metal requires the storage space to survive nesting in a read or write view.
comptime _BoundSpace[space: AddressSpace] = AddressSpace.global if is_apple_gpu() else space


struct _TensorView[
    dtype: DType, L: TensorLayout, origin: ImmOrigin,
    E: TensorEngine = DefaultEngine[element_width=1],
](_IndexedView, Copyable):
    """A borrowed device tensor read through the existing independent contract."""
    comptime Element = Scalar[Self.dtype]
    comptime Tensor = ImmTileTensor[Self.dtype, Self.L, Self.origin, Engine=Self.E]
    # An input bound at launch resides in device memory. Metal cannot
    # recover that address space after a generic descriptor is stored in
    # a nested view. Preserve the native layout, engine and borrow.
    comptime Space = _BoundSpace[Self.Tensor.address_space]
    var tensor: Self.Tensor.AddressSpaceCastType[Self.Space]
    var count: Int

    @inline(.always)
    def __init__(out self, var tensor: Self.Tensor, count: Int):
        self.tensor = tensor.address_space_cast[Self.Space]()
        self.count = count

    def __len__(self) -> Int:
        return self.count

    @inline(.always)
    def _read(self, index: Int) -> Self.Element:
        comptime assert Self.Tensor.flat_rank == 1
        comptime assert Self.Tensor.ElementType == Self.Element
        return rebind[Self.Element](self.tensor[index])


trait _PhysicalTensor(_DeviceBinding):
    """Borrow a dense native region only after proving unit stride."""
    comptime D: DType

    @staticmethod
    def contiguous(args: Self.Args) -> Bool:
        ...

    @staticmethod
    def buffer(ctx: DeviceContext, args: Self.Args) raises -> DeviceBuffer[Self.D]:
        ...


struct _TensorBinding[
    dtype: DType, L: TensorLayout, origin: ImmOrigin,
    E: TensorEngine = DefaultEngine[element_width=1],
](_PhysicalTensor):
    comptime D = Self.dtype
    comptime Direct = Self.E == DefaultEngine[element_width=1]
    comptime Args = ImmTileTensor[Self.dtype, Self.L, Self.origin, Engine=Self.E]
    comptime View = _TensorView[Self.dtype, Self.L, Self.DeviceArgs.origin, Self.DeviceArgs.Engine]
    comptime SlicedLayout = Layout[
        shape_types=DynamicCoord[.int64, Self.DeviceArgs.rank].Ts, stride_types=DynamicCoord[.int64, Self.DeviceArgs.rank].Ts
    ]
    comptime SlicedView = _TensorView[
        Self.dtype, Self.SlicedLayout, Self.DeviceArgs.origin,
        Self.DeviceArgs.Engine.OffsetResultType[TypeList.Of[Scalar[Self.DeviceArgs.linear_idx_type]]()],
    ]


    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        comptime assert args.flat_rank == 1
        _require_extent(n, Int(args.dim[0]()))

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        return Self.View(args.copy(), Int(n))

    @staticmethod
    def contiguous(args: Self.Args) -> Bool:
        return Int(args.dynamic_stride(0)) == 1

    @staticmethod
    def buffer(ctx: DeviceContext, args: Self.Args) raises -> DeviceBuffer[Self.D]:
        return args.to_device_buffer(ctx)

    @staticmethod
    def bind_slice(args: Self.DeviceArgs, n: Int32, start: Int32, stop: Int32, step: Int32) -> Self.SlicedView:
        # The logical owner has already rejected invalid bounds. Native
        # normalization therefore preserves the requested domain exactly.
        var sliced = slice_dim_as_view[Self.dtype, 0](args, Int(start), Int(stop), Int(step))
        return Self.SlicedView(sliced, Int(n))


@fieldwise_init
struct _PrefixItems[V: _IndexedView](_IndexedView):
    """Capacity positions, with no source access beyond the live prefix."""
    comptime Element = Optional[Self.V.Element]
    var source: Self.V
    var valid: Int

    def __len__(self) -> Int:
        return len(self.source)

    def _read(self, index: Int) -> Self.Element:
        if index < self.valid:
            return Optional(self.source._read(index))
        return None


struct _ValidPrefix[B: _DeviceBinding, L: _DeviceBinding](_DeviceBinding):
    """Consume a capacity-sized result and its device-resident valid length.

    The producer must establish 0 <= length <= capacity on the same stream
    before this read. The count and storage must belong to the same result
    and remain unmodified through completion. Validation checks descriptors
    only and never synchronizes to inspect the count.
    """
    comptime Direct = Self.B.Direct and Self.L.Direct
    comptime Args = _LaunchPair[Self.B.Args, Self.L.Args]
    comptime DeviceArgs = _LaunchPair[Self.B.DeviceArgs, Self.L.DeviceArgs]
    comptime View = _PrefixItems[Self.B.View]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        Self.B.validate(args.first, n)
        Self.L.validate(args.second, 1)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        comptime assert Self.L.View.Element == Int64
        var length = Self.L.bind(args.second, 1)
        return Self.View(Self.B.bind(args.first, n), Int(rebind[Int64](length._read(0))))
