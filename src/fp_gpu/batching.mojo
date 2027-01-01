"""Lift independently readable operands onto a common rectangular domain."""

from _fp_gpu._batch import _Broadcast, _ZipBinding
from _fp_gpu._binding import _DeviceBinding
from _fp_gpu._rows import _batch_fits
from ._expression import TensorExpr, _zip


enum BatchAxis:
    """Specify how an input varies in a row-major batch."""
    case item
    case sequence
    case position
    case constant


comptime _Lift[B: _DeviceBinding, axis: BatchAxis] = _Broadcast[B, axis == .sequence]


struct Batch(Copyable):
    """A checked rectangular domain of independent positions."""
    var _width: Int
    var _batches: Int

    def __init__(out self, batches: Int, width: Int) raises:
        """Describe a rectangular batch before you bind any inputs.

        Args:
            batches: Number of sequences, from 1 to 65,535.
            width: Positions in each sequence, including zero for empty rows.

        Raises:
            Error: The dimensions are out of range or the total exceeds the device index limit.
        """
        if not _batch_fits(width, batches):
            raise Error("invalid batch dimensions")
        self._width = width
        self._batches = batches

    def _check_items(self, length: Int) raises:
        if length != self._width * self._batches:
            raise Error("input length must match the entire batch")

    def axis[B: _DeviceBinding, //, kind: BatchAxis](
        self, var operand: TensorExpr[B],
    ) raises -> TensorExpr[_Lift[B, kind]]:
        """Bind exactly the required number of values before any launch.

        Parameters:
            B: Binding for the resident input expression.
            kind: Axis along which values vary.

        Args:
            operand: One value per item, sequence or position, or a single constant.

        Returns:
            A lazy expression broadcast to the entire batch.

        Raises:
            Error: The operand length differs from the number of values on that axis.
        """
        var count = self._width * self._batches
        var size = count
        var times = 1
        comptime if kind == .sequence:
            size = self._batches
            times = self._width
        elif kind == .position:
            size = self._width
            times = self._batches
        elif kind == .constant:
            size = 1
            times = count
        if len(operand) != size:
            raise Error("batch operand length does not match its axis")
        comptime Bound = _Lift[B, kind]
        var shape = SIMD[DType.int32, 2](Int32(size), Int32(times))
        return TensorExpr[Bound](Bound.Args(operand^._take(), shape), count)

    def vmap[
        L: _DeviceBinding, R: _DeviceBinding, //,
        left: BatchAxis, right: BatchAxis, T: Movable & Deinitable,
        apply: def(var L.View.Element, var R.View.Element) thin -> T,
    ](self, var x: TensorExpr[L], var y: TensorExpr[R]) raises -> TensorExpr[
        _ZipBinding[_Lift[L, left], _Lift[R, right], T, apply]
    ]:
        """Apply one independent binary stage after binding both axes.

        Parameters:
            L: Left input binding.
            R: Right input binding.
            left: Axis on which the left input varies.
            right: Axis on which the right input varies.
            T: Result type for one position.
            apply: Non-raising function of one left and one right value.

        Args:
            x: Left input consumed into the expression.
            y: Right input consumed into the expression.

        Returns:
            A lazy expression with one binary result per position.

        Raises:
            Error: Either operand has the wrong length for its axis.
        """
        var a = self.axis[left](x^)
        var b = self.axis[right](y^)
        return _zip[_Lift[L, left], _Lift[R, right], T, apply](a^, b^)
