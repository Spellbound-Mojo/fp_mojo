"""Specialize a known FP expression directly to the optional MAX Graph adapter."""

from std.python import Python, PythonObject
from fp.arrays import ParallelMonoid, Plan, Reduction, slot, stage
from fp.arrays._plan import _Node
from fp.algebra import SIMDSumMonoid
from guarded import operation


struct BoundedSum(ParallelMonoid):
    # The adapter checks length * numerator before permitting a reduction.
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def widen(var x: Int16, var bias: Int16) -> Int32:
    return Int32(x) + Int32(bias)


def subtract(var x: Int32, var y: Int16) -> Int32:
    return x - Int32(y)


def quotient(var x: Int32, var numerator: Int32) -> Int32:
    return operation(numerator)(x)


comptime Standard = type_of(
    slot[0]().slice(0, 0).map(stage[widen](Int16(0))).zip_with(
        slot[1](), stage[subtract]()
    ).map(stage[quotient](Int32(1)))
)


def lower[N: _Node, P: ParallelMonoid](
    job: Plan[N], request: Reduction[P], length: Int, other: Int, *, cpu: Bool,
) raises -> Optional[PythonObject]:
    """Recognize the exact typed tree and reduction, including function identity.

    Return None before importing the graph adapter for any other computation.
    The mask emits one zero for each rejection. No compact prefix is implied.
    """
    comptime if Plan[N] == Standard and P == BoundedSum:
        ref root = rebind[Standard](job)._node
        ref shifted = root.parent.left
        ref window = shifted.parent
        var adapter = Python.import_module("lowering")
        return Optional(adapter.compile_difference(
            length, other, Int(shifted.stage.value), Int(root.stage.value),
            window.start, window.stop, window.step, cpu=cpu,
        ))
    else:
        return None
