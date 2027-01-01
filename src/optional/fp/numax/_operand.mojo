"""Prepare composed stages once at the native device argument boundary."""

from fp.arrays._stages import _After, _And, _Append, _DeviceStage
from fp.callables.protocols import Unary
from fp.functions.composition import Composition
from std.builtin.rebind import downcast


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
