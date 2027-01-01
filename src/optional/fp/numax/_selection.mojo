"""NuMax owns stable index packing. FP evaluates only the requested stages."""

from fp.callables.protocols import Unary
from fp.callables._static import _ScalarFields
from fp.arrays._stages import _After, _And, _Append, _DeviceStage
from fp.functions.composition import Composition
from fp.iteration._views import _apply_independent
from fp.iteration._properties import _NativeScalar, _ScalarDType
from numax.core import TensorLike, count_nonzero, nonzero
from numax.core.tensor import Dynamic, empty_dyn
from std.builtin.rebind import downcast, rebind_var
from std.builtin.device_passable import DevicePassable
from std.math import ceildiv
from layout import ImmTileTensor, MutTileTensor
from max.gpu import global_idx
from max.gpu.host import DeviceContext
from ._placement import _MetalBelow, _execute, _on_host, _vector


@inline(.always)
def _write[
    F: Unary, X: TensorLike, I: TensorLike, d: DType, mark: Bool,
](
    stage: F, src: ImmTileTensor[X.dtype, X.LayoutType, _],
    indices: ImmTileTensor[I.dtype, I.LayoutType, _],
    dst: MutTileTensor[d, Dynamic[d, 1].LayoutType, _], i: Int,
):
    comptime if mark:
        comptime assert F.Out == Bool
        dst[i] = Scalar[d](Int(rebind_var[Bool](_apply_independent(stage, src[i]))))
    else:
        dst[i] = rebind_var[Scalar[d]](_apply_independent(stage, src[Int(indices[i])]))


# Stateless stages have zero size. A separate zero-byte parameter is
# invalid PTX. Keep the stage with its required extent in one MAX operand
# and let Mojo encode the fields with their native alignment.
@fieldwise_init
struct _Task[F: Unary & DevicePassable & Copyable](_ScalarFields):
    var count: Int32
    var stage: Self.F


def _kernel[
    F: Unary & DevicePassable & Copyable, X: TensorLike, I: TensorLike, d: DType, mark: Bool,
](
    task: _Task[F], src: ImmTileTensor[X.dtype, X.LayoutType, ImmAnyOrigin],
    indices: ImmTileTensor[I.dtype, I.LayoutType, ImmAnyOrigin],
    dst: MutTileTensor[d, Dynamic[d, 1].LayoutType, MutAnyOrigin],
):
    var i = global_idx.x
    if i < Int(task.count):
        _write[F, X, I, d, mark](task.stage, src, indices, dst, i)


# Mojo cannot pass a tuple of stages as one GPU operand. Pass the
# concrete result of the compile-time fold straight to the launch so
# the fold needs no separate recursive calculation of its result type.
comptime _Submit = def[T: Unary & Copyable](var T) raises


trait _Prepared:
    def _prepare[K: _Submit](self, submit: K) raises: ...


def _with_operand[F: Unary & Copyable, K: _Submit](var stage: F, submit: K) raises:
    comptime if conforms_to(F, _Prepared) and not _DeviceStage[F]:
        rebind[downcast[F, _Prepared]](stage)._prepare(submit)
    else:
        submit(stage^)


# A projection can also occur inside a later predicate. Retain the
# original node so _And still guards the entire right side at execution.
def _prepare_pair[
    F: Unary & Copyable, G: Unary & Copyable, K: _Submit, //, short_circuit: Bool,
](
    first: F, second: G, submit: K,
) raises:
    def left[A: Unary & Copyable](var a: A) raises {imm}:
        def right[B: Unary & Copyable](var b: B) raises {imm}:
            comptime if short_circuit:
                submit(_And(a.copy(), b^))
            else:
                submit(_After(a.copy(), b^))

        _with_operand(second.copy(), right)

    _with_operand(first.copy(), left)


__extension _After(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        _prepare_pair[False](self.first, self.second, submit)


__extension _And(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        _prepare_pair[True](self.first, self.second, submit)


__extension Composition(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        self._append[1](self._part[0](), submit)

    def _part[i: Int](self) -> downcast[Self.Stage[i], Unary & Copyable]:
        comptime F = downcast[Self.Stage[i], Unary & Copyable]
        return rebind[F](self._stage[i]()).copy()

    def _append[A: Unary & Copyable, K: _Submit, //, i: Int](
        self, var prefix: A, submit: K,
    ) raises:
        comptime if i == Self.Fs.length:
            _with_operand(prefix^, submit)
        else:
            var next = self._part[i]()
            var joined = _Append[A.Arg, A, type_of(next)].join(prefix^, next^)
            self._append[i + 1](joined^, submit)


def _apply[
    F: Unary & Copyable, X: TensorLike, I: TensorLike, //, gpu: Bool, d: DType, mark: Bool,
](stage: F, x: X, indices: I) raises -> Dynamic[d, 1]:
    var n = indices.size()
    var ctx = x.context()
    var out = empty_dyn[d, 1](n, ctx=ctx)
    if n:
        var src = x.tile()
        var positions = indices.tile()
        var dst = out.tile()
        comptime if gpu:
            # MAX elementwise requires implicitly copyable register captures.
            # FP stages instead supply a native device argument encoder.
            def submit[T: Unary & Copyable](var op: T) raises {imm}:
                comptime assert _DeviceStage[T], (
                    "tensor stages must be DevicePassable trivial values with device_type equal to Self"
                )
                comptime Arg = downcast[T, Unary & DevicePassable & Copyable]
                var device = rebind_var[DeviceContext[]](ctx)
                var task = _Task[Arg](Int32(n), rebind_var[Arg](op^))
                device.enqueue_function[_kernel[Arg, X, I, d, mark]](
                    task, src, positions, dst, grid_dim=ceildiv(n, 128), block_dim=128
                )

            _with_operand(stage.copy(), submit)
        else:
            for i in range(n):
                _write[F, X, I, d, mark](stage, src, positions, dst, i)
        ctx.synchronize()
    return out^


def _mask[X: TensorLike, P: Unary & Copyable, //, gpu: Bool](
    x: X, predicate: P,
) raises -> Dynamic[.int32, 1]:
    _vector(x)
    if x.size() > Int(Int32.max):
        raise Error("selection exceeds the native count range")
    return _apply[gpu, .int32, True](predicate, x, x)


def _count[X: TensorLike, P: Unary & Copyable](x: X, predicate: P) raises -> Int:
    def launch[gpu: Bool]() raises {imm x, imm predicate} -> Int:
        # NuMax 0.5 count_nonzero uses reduce_all. On Metal it can return
        # zero at O0, and at O1 from the first two-pass input size onward.
        comptime if _MetalBelow[gpu, 2]:
            if x.size() >= 65536:
                raise Error("two-pass guarded count on Metal requires -O2 or -O3")
            comptime if _MetalBelow[gpu, 1]:
                if x.size():
                    raise Error("nonempty guarded count on Metal requires at least -O1")
        var mask = _mask[gpu](x, predicate)
        return count_nonzero[gpu=gpu](mask)

    return _execute(_on_host(x), launch)


def _compact[X: TensorLike, P: Unary & Copyable, F: Unary & Copyable](
    x: X, predicate: P, projection: F,
) raises -> Dynamic[_ScalarDType[F.Out], 1]:
    comptime assert _NativeScalar[F.Out], "selection requires a scalar projection"
    comptime d = _ScalarDType[F.Out]

    def launch[gpu: Bool]() raises {imm x, imm predicate, imm projection} -> Dynamic[d, 1]:
        var mask = _mask[gpu](x, predicate)
        var indices = nonzero[gpu=gpu](mask)
        return _apply[gpu, d, False](projection, x, indices)

    return _execute(_on_host(x), launch)
