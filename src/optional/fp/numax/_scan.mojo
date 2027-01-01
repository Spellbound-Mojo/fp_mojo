"""Apply the plan's sequential transition independently across rows."""

from fp.arrays._terminals import _FoldRows, _RowSink, _Seeded, _require_slots
from fp.arrays.terminals import _scan_row
from fp.callables._scan import _Carry
from fp.iteration._properties import _NativeScalar, _ScalarDType
from numax.core import TensorLike
from numax.core.tensor import Dynamic, empty_dyn
from std.builtin.rebind import rebind_var, downcast
from fp.iteration._sources import _IndexedView
from fp.iteration.consumers import Fold, _FormOf, _Component
from fp.iteration._views import _map_independent
from fp.arrays._stages import stage as _stage
from fp.algebra._parallel import ParallelMonoid
from ._ordered import _ordered
from ._results import _Columns, _Vectors, _Cell, _Destination
from fp.arrays._plan import _Node
from ._binding import _Action, _Writer, _run
from ._read import _each_read
from ._matrix import _row_buffer, _RowShape, _RowValues
from ._placement import _linear, _Context, _MetalBelow, _on_host, _vector


comptime _Outputs[R: _Seeded, matrix: Bool = False] = Tuple[
    Dynamic[_ScalarDType[R.Carry], 1], _RowValues[_ScalarDType[R.Emission], matrix]
]


def _scan[matrix: Bool, R: _Seeded, N: _Node, S: TensorLike, *Xs: TensorLike](
    node: N, shape: _RowShape, seeds: S, *inputs: *Xs,
) raises -> _Outputs[R, matrix]:
    comptime assert R.Carry == Scalar[S.dtype], "seed dtype must match the carry"
    comptime assert _NativeScalar[R.Emission], "tensor scan must emit a native scalar"
    comptime out_type = _ScalarDType[R.Emission]
    _ = _on_host(seeds, inputs[0])
    _vector(seeds)

    def consume[gpu: Bool, V: _IndexedView & Copyable](
        ctx: _Context, view: V,
    ) raises {imm seeds, imm shape} -> _Outputs[R, matrix]:
        comptime assert R.Input == V.Element, "input dtype must match the transition"
        var rows = shape.rows
        var width = shape.width(len(view))
        if seeds.size() != rows:
            raise Error("scan requires one seed per sequence")
        # With Mojo 1.3 on Metal the transition can be skipped at O0–O2,
        # returning unchanged seeds and leaving the emissions unwritten.
        comptime if _MetalBelow[gpu, 3]:
            if rows and width:
                raise Error("nonempty tensor scan on Metal requires -O3")
        var final = empty_dyn[S.dtype, 1](rows, ctx=ctx)
        var output = _row_buffer[out_type, matrix](ctx, rows, width)
        var initial = seeds.tile()
        var dst = _linear(output)
        var sums = final.tile()
        var extent = Int64(width)

        def emit(target: type_of(dst), i: Int, var value: R.Emission):
            target[i] = rebind_var[Scalar[out_type]](value^)

        def scan_row[A: _IndexedView](row: Int, src: A) {var}:
            var carry = _Carry(rebind_var[R.Carry](initial[row]))
            _scan_row[R.Reverse, R.Input, R.Emission, R._advance, emit](
                src, row, Int(extent), carry, dst
            )
            sums[row] = rebind_var[Scalar[S.dtype]](carry.take())

        _each_read[gpu](ctx, rows, view, scan_row)
        ctx.synchronize()
        return (rebind_var[Dynamic[_ScalarDType[R.Carry], 1]](final^), output^)

    return _run[matrix](node, consume, *inputs)


@fieldwise_init
struct _Finish[C: Fold, make: def() thin -> C, D: _Destination](_Destination):
    comptime Value = Self.C.Acc
    var output: Self.D

    def put(self, i: Int, var value: Self.Value):
        comptime assert Self.C.Out == Self.D.Value
        var result = _Component[Self.C, Never].finish(Self.make(), value^)
        self.output.put(i, rebind_var[Self.D.Value](result^))


@fieldwise_init
struct _FoldEach[C: Fold, make: def() thin -> C, parallel: AnyType](
    _Action, _RowSink, _Writer where _NativeScalar[C.Out],
):
    comptime Storage = downcast[_FormOf[Self.C, _Vectors], _Columns]
    comptime Out = Self.Storage.Out
    var shape: _RowShape

    def __init__(out self, rows: Int):
        self.shape = _RowShape(rows)

    def _prepare[gpu: Bool](self, n: Int) raises -> Int64:
        var width: Int
        comptime if Self.parallel != NoneType:
            width = self.shape.ordered_width(n)
        else:
            width = self.shape.width(n)
        # At O0 Metal can skip the fold and at O1/O2 the linker can
        # fail on its kernel. Even empty rows must call start and finish.
        comptime if _MetalBelow[gpu, 3]:
            raise Error("tensor row fold on Metal requires -O3")
        return Int64(width)

    def run[gpu: Bool, V: _IndexedView & Copyable](self, ctx: _Context, view: V) raises -> Self.Out:
        var width = self._prepare[gpu](len(view))

        def output[D: _Destination](var dst: D) raises {imm}:
            self._fill[gpu](ctx, view, width, dst)

        return Self.Storage.allocate(ctx, self.shape.rows, output)

    def write[gpu: Bool, V: _IndexedView & Copyable, O: TensorLike](
        self, ctx: _Context, view: V, mut out: O,
    ) raises -> Int:
        var width = self._prepare[gpu](len(view))
        _require_slots(self.shape.rows, out.size())
        self._fill[gpu](ctx, view, width, _Cell(out.tile()))
        return self.shape.rows

    # A singleton summary reuses the consumer's own transformations.
    # Final mappings belong only to the write of the completed row.
    comptime Part = _Component[Self.C, Never]

    @staticmethod
    def _term[T: Movable & Deinitable](var x: T) -> Self.C.Acc:
        var c = Self.make()
        var acc = Self.Part.start(c)
        comptime if T == Self.C.Input:
            return Self.Part.step(c, acc^, rebind[Self.C.Input](x))
        else:
            comptime assert T == Optional[Self.C.Input], "row fold input must match the producer"
            ref present = rebind[Optional[Self.C.Input]](x)
            if present:
                return Self.Part.step(c, acc^, present.value())
            return acc^

    def _fill[V: _IndexedView & Copyable, D: _Destination, //, gpu: Bool](
        self, ctx: _Context, view: V, width: Int64, dst: D,
    ) raises:
        comptime assert D.Value == Self.C.Out, "destination must match the consumer result"
        comptime if _MetalBelow[gpu, 3]:
            pass
        elif Self.parallel != NoneType:
            comptime P = downcast[Self.parallel, ParallelMonoid]
            comptime d = _ScalarDType[Self.C.Acc]
            comptime assert Self.C.Acc == Scalar[d]
            var terms = _map_independent(view.copy(), _stage[Self._term[V.Element]]())
            var result = _Finish[Self.C, Self.make, D](dst)
            _ = _ordered[gpu, d, P, False](ctx, terms, self.shape.rows, Int(width), result)
        else:
            def reduce_row[A: _IndexedView](row: Int, src: A) {var dst, var width}:
                var value = _FoldRows[Self.C, Self.make]._at(src, row, Int(width))
                dst.put(row, rebind_var[D.Value](value^))

            _each_read[gpu](ctx, self.shape.rows, view, reduce_row)
            ctx.synchronize()
