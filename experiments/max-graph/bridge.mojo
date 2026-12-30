"""Recognize stages before loading Python and lower directly to standard MAX ops."""

from std.python import Python, PythonObject
from fp.arrays import (
    Dense, ParallelMonoid, Plan, Reduction, add, subtract, multiply,
    convert, positive_quotient,
)
from fp.callables import Unary, Binary
from fp.arrays._math import _unary_symbol, _binary_symbol
from fp.arrays._plan import _Node, _Visitor
from fp.iteration._properties import _NativeScalar, _ScalarDType
from fp.iteration._views import _window
from fp.algebra import SIMDSumMonoid


struct BoundedSum(ParallelMonoid):
    # All partial sums fit whenever every term is nonnegative and the
    # maximum possible sum fits. The adapter verifies this proof below.
    comptime Algebra = SIMDSumMonoid[.int32, 1]


@fieldwise_init
struct _Term(Movable):
    var dtype: DType
    var n: Int
    var bound: Int
    var emit: Optional[PythonObject]


@fieldwise_init
struct _Graph(_Visitor):
    # Preflight traverses the same typed tree without importing MAX or
    # initializing Python. Emission builds closures for a single graph scope.
    comptime Value = Optional[_Term]
    var length: Int
    var other: Int
    var adapter: Optional[PythonObject]

    def input[i: Int](self) raises -> Self.Value:
        comptime if i > 1:
            return None
        var n = self.length if i == 0 else self.other
        if n <= 0:
            return None
        var result = _Term(.int16, n, -1, None)
        if self.adapter:
            result.emit = self.adapter.value().input_at(i)
        return Optional(result^)

    def extent(self, parent: Self.Value) -> Int:
        return parent.value().n if parent else 0

    def window(self, var parent: Self.Value, start: Int, stop: Int, step: Int) raises -> Self.Value:
        if not parent:
            return None
        var term = parent.take()
        term.n = len(_window(term.n, start, stop, step))
        if not term.n:
            return None
        if self.adapter:
            term.emit = self.adapter.value().restricted(term.emit.value(), start, stop, step)
        return Optional(term^)

    def unary[F: Unary & Copyable](self, var parent: Self.Value, op: F) raises -> Self.Value:
        if not parent:
            return None
        var term = parent.take()
        comptime if _NativeScalar[F.Arg]:
            comptime d = _ScalarDType[F.Arg]
            comptime if d == DType.int16 or d == DType.int32:
                if term.dtype != d:
                    return None
                comptime symbol = _unary_symbol[F]()
                comptime T = Scalar[d]
                comptime Plus = type_of(add(T(0)))
                comptime Minus = type_of(subtract(T(0)))
                comptime Times = type_of(multiply(T(0)))
                comptime Quotient = type_of(positive_quotient(T(1)))
                term.bound = -1
                comptime if F == type_of(convert[.int16, .int32]()):
                    term.dtype = .int32
                    if self.adapter:
                        term.emit = self.adapter.value().widened(term.emit.value())
                elif symbol == "guard/":
                    var amount = Int(rebind[Quotient](op).value)
                    if amount <= 0:
                        return None
                    term.bound = amount
                    if self.adapter:
                        term.emit = self.adapter.value().projected(term.emit.value(), amount)
                elif symbol == "add/" or symbol == "sub/" or symbol == "mul/":
                    if self.adapter:
                        ref a = self.adapter.value()
                        comptime if symbol == "add/":
                            term.emit = a.add_value(term.emit.value(), Int(rebind[Plus](op).value))
                        elif symbol == "sub/":
                            term.emit = a.subtract_value(term.emit.value(), Int(rebind[Minus](op).value))
                        else:
                            term.emit = a.multiply_value(term.emit.value(), Int(rebind[Times](op).value))
                elif symbol == "square/":
                    if self.adapter:
                        term.emit = self.adapter.value().squared(term.emit.value())
                elif symbol == "abs/":
                    if self.adapter:
                        term.emit = self.adapter.value().magnitude(term.emit.value())
                else:
                    return None
                return Optional(term^)
        return None

    def binary[F: Binary & Copyable](
        self, var left: Self.Value, var right: Self.Value, op: F,
    ) raises -> Self.Value:
        if not left or not right:
            return None
        var x = left.take()
        var y = right.take()
        comptime if _NativeScalar[F.First]:
            comptime d = _ScalarDType[F.First]
            comptime if d == DType.int16 or d == DType.int32:
                comptime symbol = _binary_symbol[F]()
                comptime if symbol == "add/" or symbol == "sub/" or symbol == "mul/":
                    if x.dtype != d or y.dtype != d:
                        return None
                    x.n = min(x.n, y.n)
                    x.bound = -1
                    if self.adapter:
                        ref a = self.adapter.value()
                        comptime if symbol == "add/":
                            x.emit = a.add_pair(x.emit.value(), y.emit.value())
                        elif symbol == "sub/":
                            x.emit = a.subtract_pair(x.emit.value(), y.emit.value())
                        else:
                            x.emit = a.multiply_pair(x.emit.value(), y.emit.value())
                    return Optional(x^)
        return None


def lower[N: _Node, R: Copyable & Deinitable](
    job: Plan[N], request: R, length: Int, other: Int, *, cpu: Bool,
) raises -> Optional[PythonObject]:
    """Compile a supported dense job or a proven sum over two Int16 slots."""
    comptime total = R == Reduction[BoundedSum]
    comptime if total or R == Dense:
        var builder = _Graph(length, other, None)
        var check = job._node._visit(builder)
        if not check or length <= 0 or other <= 0:
            return None
        comptime if total:
            ref term = check.value()
            if term.dtype != DType.int32 or term.bound <= 0 or term.n > Int(Int32.max) // term.bound:
                return None
        builder.adapter = Python.import_module("lowering")
        var tree = job._node._visit(builder)
        return Optional(builder.adapter.value().compile_plan(
            length, other, tree.value().emit.value(), Bool(total), cpu=cpu,
        ))
    return None
