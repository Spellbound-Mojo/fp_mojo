"""Specialize staging against the operand's original native span."""

trait _Stager:
    comptime Buffer[dtype: DType]: Movable & Deinitable

    def stage[dtype: DType, o: ImmOrigin, M: Movable & Deinitable](
        mut self, i: Int, xs: Span[Scalar[dtype], o], mirror: Optional[M],
    ) raises -> Self.Buffer[dtype]: ...
