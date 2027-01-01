"""Pass a prepared independent view to a MAX traversal without copying its owner."""

from fp.callables._static import _ScalarFields
from fp.callables.protocols import Unary
from fp.iteration._sources import _IndexedView
from fp.arrays.indexed import _Pairs
from fp.arrays._terminals import _require_slots
from fp.iteration._views import _Joined, _Pointwise, _Reindexed, _Stride, _ZipView, _map_independent
from max.gpu import global_idx
from max.gpu.host import DeviceContext
from numax.core import TensorLike
from layout import TensorLayout
from ._results import _vector_layout, _Buffer, _Destination, _Cell, _Storage, _Columns
from std.builtin.rebind import downcast, rebind_var
from std.builtin.device_passable import DevicePassable
from std.math import ceildiv
from ._operand import _with_operand
from ._placement import _Context, _each, _linear
from std.utils.coord import Coord


comptime _Source = def[T: _IndexedView & Copyable](var T) raises


trait _PrepareView:
    def _prepare_view[K: _Source](self, submit: K) raises: ...


def _with_view[V: _IndexedView & Copyable, K: _Source](view: V, submit: K) raises:
    comptime if conforms_to(V, _PrepareView) and not conforms_to(V, _ScalarFields):
        rebind[downcast[V, _PrepareView]](view)._prepare_view(submit)
    else:
        submit(view.copy())


__extension _Pointwise(_PrepareView):
    def _prepare_view[K: _Source](self, submit: K) raises:
        comptime F = downcast[Self.S, Unary & Copyable]
        comptime V = downcast[Self.V, _IndexedView & Copyable]

        def parent[A: _IndexedView & Copyable](var source: A) raises {imm}:
            def apply[B: Unary & Copyable](var stage: B) raises {imm}:
                comptime assert A.Element == B.Arg and B.Error == Never
                submit(_map_independent(source.copy(), stage^))

            _with_operand(rebind[F](self.operands).copy(), apply)

        _with_view(rebind[V](self.source), parent)


# Native Int is not a device argument. Only the representation changes
# after binding has composed and checked the half-open intervals.
@fieldwise_init
struct _Positions(_IndexedView, _ScalarFields):
    comptime Element = Int
    var start: Int64
    var count: Int64
    var step: Int64

    def __len__(self) -> Int:
        return Int(self.count)

    @inline(.always)
    def _read(self, index: Int) -> Int:
        return _Stride(Int(self.start), len(self), Int(self.step))._read(index)


__extension _Stride(_PrepareView):
    def _prepare_view[K: _Source](self, submit: K) raises:
        submit(_Positions(Int64(self.start), Int64(len(self)), Int64(self.step)))


__extension _Reindexed(_PrepareView):
    def _prepare_view[K: _Source](self, submit: K) raises:
        comptime assert not Self.recheck
        comptime V = downcast[Self.V, _IndexedView & Copyable]
        comptime I = downcast[Self.I, _IndexedView & Copyable]

        def parent[A: _IndexedView & Copyable](var source: A) raises {imm}:
            def positions[B: _IndexedView & Copyable](var indices: B) raises {imm}:
                submit(_Reindexed(source.copy(), indices^))

            _with_view(rebind[I](self.positions), positions)

        _with_view(rebind[V](self.source), parent)


__extension _ZipView(_PrepareView):
    def _prepare_view[K: _Source](self, submit: K) raises:
        # Indexed.zip_with stores the pair here. Its enclosing pointwise
        # view owns the binary operation and preserves the operand order.
        comptime assert Self == _Pairs[Self.L, Self.R]

        def bind[A: _IndexedView & Copyable, B: _IndexedView & Copyable](var a: A, var b: B) raises {imm}:
            submit(_Pairs[A, B](a^, b^))

        _sources(self.left, self.right, bind)


__extension _Joined(_PrepareView):
    def _prepare_view[K: _Source](self, submit: K) raises:
        def bind[A: _IndexedView & Copyable, B: _IndexedView & Copyable](var a: A, var b: B) raises {imm}:
            submit(_Joined[A, B, Self.chain](a^, b^))

        _sources(self.left, self.right, bind)


def _sources[
    L: _IndexedView, R: _IndexedView, K: def[A: _IndexedView & Copyable, B: _IndexedView & Copyable](var A, var B) raises,
](lhs: L, rhs: R, submit: K) raises:
    def left[A: _IndexedView & Copyable](var a: A) raises {imm}:
        def right[B: _IndexedView & Copyable](var b: B) raises {imm}:
            submit(a.copy(), b^)

        _with_view(rebind[downcast[R, _IndexedView & Copyable]](rhs), right)

    _with_view(rebind[downcast[L, _IndexedView & Copyable]](lhs), left)


def _kernel[V: _IndexedView, F: def[T: _IndexedView](Int, T)](view: V, f: F, count: Int64):
    var i = global_idx.x
    if i < Int(count):
        f(i, view)


# MAX elementwise takes register-passable captures. An indexed view
# can contain a user-defined device encoder. Keep the view separate
# from the closure and let MAX encode both arguments at submission.
def _each_read[
    V: _IndexedView & Copyable, F: def[T: _IndexedView](Int, T) & DevicePassable & ImplicitlyCopyable & RegisterPassable,
    //, gpu: Bool,
](ctx: _Context, n: Int, view: V, f: F) raises:
    if not n:
        return
    comptime if gpu:
        def submit[T: _IndexedView & Copyable](var src: T) raises {imm}:
            comptime assert conforms_to(T, _ScalarFields), "tensor stages must be DevicePassable trivial values with device_type equal to Self"
            comptime A = downcast[T, _IndexedView & _ScalarFields]
            comptime assert T.Element == V.Element

            var device = rebind_var[DeviceContext[]](ctx)
            device.enqueue_function[_kernel[A, F]](
                rebind_var[A](src^), f, Int64(n), grid_dim=ceildiv(n, 128), block_dim=128
            )

        _with_view(view, submit)
    else:
        # The CPU traversal completes while the source is still borrowed.
        var source = Pointer(to=view)

        def visit[w: Int, alignment: Int = 1](pos: Coord) {var source, var f}:
            f(Int(pos[0]), source[])

        _each[False](ctx, n, visit)


def _dense[V: _IndexedView & Copyable, //, gpu: Bool, Storage: _Columns = _Storage[V.Element]](
    ctx: _Context, view: V,
) raises -> Storage.Out:
    return rebind_var[Storage.Out](_materialize[gpu, Storage](ctx, view, _vector_layout(len(view))))


def _materialize[V: _IndexedView & Copyable, L: TensorLayout, //, gpu: Bool, Storage: _Columns](
    ctx: _Context, view: V, layout: L,
) raises -> Storage.Output[L]:
    def output[D: _Buffer](var dst: D) raises {imm}:
        _fill[gpu](ctx, view, dst)

    return Storage.allocate(ctx, layout, output)


def _write[V: _IndexedView & Copyable, O: TensorLike, //, gpu: Bool](
    ctx: _Context, view: V, mut target: O,
) raises:
    comptime assert V.Element == Scalar[O.dtype], "destination must match the projection"
    _require_slots(len(view), target.size())
    _fill[gpu](ctx, view, _Cell(_linear(target)))


def _fill[V: _IndexedView & Copyable, D: _Destination, //, gpu: Bool](
    ctx: _Context, view: V, dst: D,
) raises:
    comptime assert V.Element == D.Value

    def write[T: _IndexedView](i: Int, src: T) {var dst}:
        dst.put(i, rebind_var[D.Value](src._read(i)))

    if len(view):
        _each_read[gpu](ctx, len(view), view, write)
        ctx.synchronize()
