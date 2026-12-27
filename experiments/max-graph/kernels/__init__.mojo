"""Fixed-shape custom operation for the isolated MAX Graph client."""

import extensibility
from extensibility import Input, Output, Tensor, TileTensorable
from max.gpu.host import DeviceContext
from launch import enqueue
from recurrence import enqueue as enqueue_recurrence
from layout import TileTensor, row_major


@extensibility.register("fp_guarded")
struct GuardedProjection:
    @staticmethod
    def execute[numerator: Int](
        output: Some[Output & Tensor], source: Some[Input & Tensor], ctx: DeviceContext,
    ) raises:
        comptime T = type_of(source)
        comptime U = type_of(output)
        comptime assert T.rank == 1 and U.rank == 1
        comptime assert T.dtype == U.dtype, "fp_guarded requires equal input and output dtypes"
        comptime assert conforms_to(T, TileTensorable) and conforms_to(U, TileTensorable)
        comptime assert 0 < numerator <= Int(Scalar[T.dtype].max)
        comptime if ctx.target.is_gpu():
            enqueue(ctx, source.to_tile_tensor[T.dtype]().as_imm(),
                    output.to_tile_tensor[T.dtype](), Scalar[T.dtype](numerator))
        else:
            raise Error("fp_guarded requires an accelerator")


@extensibility.register("fp_scan")
struct BatchedScan:
    @staticmethod
    def execute[width: Int, batches: Int, reverse: Bool](
        final: Some[Output & Tensor], output: Some[Output & Tensor],
        source: Some[Input & Tensor], first: Some[Input & Tensor],
        second: Some[Input & Tensor], ctx: DeviceContext,
    ) raises:
        comptime T = type_of(source)
        comptime A = type_of(first)
        comptime B = type_of(second)
        comptime F = type_of(final)
        comptime Y = type_of(output)
        comptime assert T.rank == 1 and A.rank == 1 and B.rank == 1 and F.rank == 1 and Y.rank == 1, "fp_scan requires rank-one tensors"
        comptime assert T.dtype == A.dtype and T.dtype == B.dtype and T.dtype == F.dtype and T.dtype == Y.dtype, "fp_scan requires equal dtypes"
        comptime assert width >= 0 and batches > 0
        comptime assert conforms_to(T, TileTensorable) and conforms_to(A, TileTensorable) and conforms_to(B, TileTensorable) and conforms_to(F, TileTensorable) and conforms_to(Y, TileTensorable)
        comptime if ctx.target.is_gpu():
            var xs = source.to_tile_tensor[T.dtype]().as_imm()
            var a = first.to_tile_tensor[T.dtype]().as_imm()
            var b = second.to_tile_tensor[T.dtype]().as_imm()
            var f = final.to_tile_tensor[T.dtype]()
            var y = output.to_tile_tensor[T.dtype]()
            if Int(xs.dim[0]()) != width * batches or Int(a.dim[0]()) != batches or Int(b.dim[0]()) != batches or Int(f.dim[0]()) != 2*batches or Int(y.dim[0]()) != width*batches:
                raise Error("fp_scan requires exact declared extents")
            # MAX supplies contiguous outputs. Adapt their fixed layout to the
            # executor's dense dynamic layout while retaining pointer origins.
            var ends = TileTensor(f.unsafe_ptr(), row_major(2*batches))
            var items = TileTensor(y.unsafe_ptr(), row_major(width*batches))
            enqueue_recurrence[reverse](ctx, xs, a, b, ends, items, width, batches)
        else:
            raise Error("fp_scan requires an accelerator")
