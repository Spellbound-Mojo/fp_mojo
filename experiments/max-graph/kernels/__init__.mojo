"""Fixed-shape custom operation for the isolated MAX Graph client."""

import extensibility
from extensibility import Input, Output, Tensor, TileTensorable
from max.gpu.host import DeviceContext
from launch import enqueue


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
