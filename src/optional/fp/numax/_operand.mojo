"""Prepare composed stages once at the native device argument boundary."""

from fp.arrays._plan import _Contribution
from fp.iteration._selection import _guarded, _Rule, _ValidGuard
from fp.arrays._stages import _After, _And, _Append, _DeviceStage, _OnPresent
from fp.callables._static import _StageSource
from fp.callables.protocols import Binary, Unary
from fp.functions.tupled import Tupled
from fp.functions.flipped import Flipped
from fp.callables.products import MappedPair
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
    F: Unary & Copyable, G: Unary & Copyable,
    K: def[A: Unary & Copyable, B: Unary & Copyable](var A, var B) raises,
](
    first: F, second: G, submit: K,
) raises:
    def left[A: Unary & Copyable](var a: A) raises {imm}:
        def right[B: Unary & Copyable](var b: B) raises {imm}:
            submit(a.copy(), b^)

        _with_operand(second.copy(), right)

    _with_operand(first.copy(), left)


__extension _After(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        def join[A: Unary & Copyable, B: Unary & Copyable](var a: A, var b: B) raises {imm submit}:
            submit(_After(a^, b^))

        _prepare_pair(self.first, self.second, join)


__extension _OnPresent(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        def wrap[G: Unary & Copyable](var stage: G) raises {imm submit}:
            submit(_OnPresent[G, Self.filtering](stage^))

        _with_operand(self.stage.copy(), wrap)


__extension _And(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        def join[A: Unary & Copyable, B: Unary & Copyable](var a: A, var b: B) raises {imm submit}:
            submit(_And(a^, b^))

        _prepare_pair(self.first, self.second, join)


# A positional zip has already made its two inputs a local pair.
# Unpack that pair once at the binary head, then use the unary tail.
trait _PairInput:
    def _paired[K: _Submit, //, swap: Bool](self, submit: K) raises: ...


def _pair_input[F: Movable & Deinitable, K: _Submit, //, swap: Bool](f: F, submit: K) raises:
    comptime assert conforms_to(F, _PairInput), "tensor stages must be DevicePassable trivial values with device_type equal to Self"
    rebind[downcast[F, _PairInput]](f)._paired[swap](submit)


__extension Tupled(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        _pair_input[False](self._function, submit)


__extension Flipped(_PairInput):
    def _paired[K: _Submit, //, swap: Bool](self, submit: K) raises:
        _pair_input[not swap](self._function, submit)


__extension MappedPair(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        def restore[A: Unary & Copyable](var stage: A) raises {imm submit}:
            submit(MappedPair[A, Self.Other, Self.first](stage^))

        comptime F = downcast[Self.F, Unary & Copyable]
        _with_operand(rebind[F](self.function).copy(), restore)


__extension Composition(_Prepared, _PairInput):
    def _paired[K: _Submit, //, swap: Bool](self, submit: K) raises:
        comptime assert Self.arity == 2
        comptime B = downcast[Self.Ordered[0], Binary & Copyable]
        var head = rebind[B](self._stage[0]()).copy()
        comptime if swap:
            self._append[1](Tupled(Flipped(head^)), submit)
        else:
            self._append[1](Tupled(head^), submit)

    def _prepare[K: _Submit](self, submit: K) raises:
        # Ordered and _stage own the logical order for both flow and compose.
        # Only the head can have a different arity from the tail.
        self._append[1](self._part[0](), submit)

    def _part[i: Int](self) -> downcast[Self.Ordered[i], Unary & Copyable]:
        comptime F = downcast[Self.Ordered[i], Unary & Copyable]
        return rebind[F](self._stage[i]()).copy()

    def _append[A: Unary & Copyable, K: _Submit, //, i: Int](
        self, var prefix: A, submit: K,
    ) raises:
        comptime if i == Self.Ordered.length:
            _with_operand(prefix^, submit)
        else:
            var next = self._part[i]()
            var joined = _Append[A.Arg, A, type_of(next)].join(prefix^, next^)
            self._append[i + 1](joined^, submit)


__extension _Rule(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        def join[A: Unary & Copyable, B: Unary & Copyable](var a: A, var b: B) raises {imm submit}:
            comptime assert _ValidGuard[A, B]
            submit(_guarded(a^, b^))

        ref test = rebind[downcast[Self.P, _StageSource]](self.predicate)
        ref project = rebind[downcast[Self.F, _StageSource]](self.projection)
        _prepare_pair(test._stage_value(), project._stage_value(), join)


__extension _Contribution(_Prepared):
    def _prepare[K: _Submit](self, submit: K) raises:
        def wrap[R: Unary & Copyable](var read: R) raises {imm submit}:
            submit(_Contribution[R, Self.P](read^))

        _with_operand(self.rule.copy(), wrap)
