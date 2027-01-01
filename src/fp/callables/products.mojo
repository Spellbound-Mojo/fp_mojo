"""Move both elements out of a native pair without copying either."""
from std.builtin.rebind import rebind_var, rebind, downcast
from fp.callables._static import _ScalarFields, _DeviceValue
from std.builtin.variadics import TypeList
from .protocols import Binary, UnaryContract, Unary, OnceUnary, MutableUnary, BinaryContract
from .invoke import call_once, call_repeated, RepeatableUnary, _OnceBinaryAvailable
from ._receiver import _SharedUnaryRef, _binary_once_as
from ._views import _UnaryViewable
from fp._internal.errors import _ErrorCompatible


comptime _OptionalCell[T: Movable & Deinitable]: Movable & Deinitable = Optional[T]


def _call_pair_as[E: Movable & Deinitable, F: BinaryContract & Movable & Deinitable](
    var function: F, var pair: Tuple[F.First, F.Second]
) raises E -> F.Out where _ErrorCompatible[E, F.Error] and _OnceBinaryAvailable[F]:
    """Transfer a native pair to one binary call through the canonical receiver."""
    var (first, second) = pair^
    return _binary_once_as[E](function^, first^, second^)


def _owned_cells[*Ts: Movable & Deinitable](
    var values: Tuple[*Ts]
) -> Tuple[*Ts.Map[_OptionalCell]()]:
    """Give each tuple element an independently movable slot."""
    comptime Slots = Ts.Map[_OptionalCell]()
    comptime assert Slots.all_conforms_to[Defaultable]()
    var cells = Tuple[*Slots]()
    def store[i: Int](var value: Ts[i]) {ref cells}:
        comptime assert Slots[i] == Optional[Ts[i]]
        rebind[Optional[Ts[i]]](cells[i]) = Optional(value^)
    values^.consume_elements(store)
    return cells^


@fieldwise_init
struct _AppendTuple[B: Movable & Deinitable, *As: Movable & Deinitable](Binary, OnceUnary, Copyable, Defaultable):
    comptime First = Tuple[*Self.As]
    comptime Second = Self.B
    comptime Out = Tuple[*TypeList._Concat[Self.As.values, TypeList.Of[Trait=Movable & Deinitable, Self.B]().values]()]
    comptime Arg = Tuple[Self.First, Self.Second]

    def call_once(deinit self, var arg: Self.Arg) -> Self.Out:
        return _call_pair_as[Never](self^, arg^)

    def call(self, var first: Self.First, var second: Self.Second) -> Self.Out:
        var joined = first^.concat((second^,))
        comptime assert type_of(joined) == Self.Out
        return rebind_var[Self.Out](joined^)


@fieldwise_init
struct _WithSecond[A: Movable & Deinitable, S: Movable & Deinitable](OnceUnary, MutableUnary where conforms_to(S, Copyable)):
    """Pair each base payload with an owned second value; repeated pairing copies it."""
    var second: Self.S
    comptime Arg = Self.A
    comptime Out = Tuple[Self.A, Self.S]
    def call_once(deinit self, var arg: Self.Arg) -> Self.Out:
        return Tuple(arg^, self.second^)
    def call_mut(mut self, var arg: Self.Arg) -> Self.Out:
        comptime C = downcast[Self.S, Copyable & Deinitable]
        return Tuple(arg^, rebind_var[Self.S](rebind[C](self.second).copy()))


@fieldwise_init
struct MappedPair[F: UnaryContract & Movable & Deinitable, Other: Movable & Deinitable, first: Bool](
    OnceUnary, Unary where conforms_to(F, Unary),
    _UnaryViewable where conforms_to(F, Unary),
    MutableUnary where RepeatableUnary[F], Copyable where conforms_to(F, Copyable),
    _ScalarFields where _DeviceValue[F],
):
    """Transform one pair element and move the other through unchanged.

    Returned by `fp.functions.first` and `fp.functions.second`. The callback
    moves into the wrapper without being called or copied. Calls consume the
    pair, apply the callback to its selected element, and return a new pair.
    The other element needs no copy capability. Exact result and error types,
    receiver requirements and embedded origins are preserved.

    Named shared wrappers can be reused by borrow in supported unary operations.
    Move the wrapper to transfer its callback. Mutable calls retain callback
    state, and consuming calls transfer its captures to the selected invocation.

    Parameters:
        F: The unary library callback's type.
        Other: The untouched pair element's type.
        first: Whether the selected element is first rather than second.
    """
    var function: Self.F
    comptime Arg = Tuple[Self.F.Arg, Self.Other] if Self.first else Tuple[Self.Other, Self.F.Arg]
    comptime Out = Tuple[Self.F.Out, Self.Other] if Self.first else Tuple[Self.Other, Self.F.Out]
    comptime Error = Self.F.Error
    comptime _View[o: ImmOrigin] = _SharedUnaryRef[downcast[Self, Unary], o]

    def _unary_view[o: ImmOrigin](ref[o] self) -> Self._View[o]:
        comptime assert conforms_to(Self.F, Unary)
        return Self._View[o](Pointer(to=self))

    def call(self, var arg: Self.Arg) raises Self.Error -> Self.Out:
        """Transform the selected element through a shared callback receiver.

        Args:
            arg: The native pair, consumed without copying either element.

        Returns:
            The mapped pair with its untouched element transferred unchanged.

        Raises:
            The callback's exact error type.
        """
        comptime assert conforms_to(Self.F, Unary), "pair mapping: a shared call requires a Unary"
        comptime C = downcast[Self.F, Unary]
        # Borrow the stored field directly. Passing a pointer to the
        # receiver through a consuming adapter loses captures on Metal at O0.
        var (value, other) = Self._parts(arg^)
        var mapped = rebind[C](self.function).call(rebind_var[C.Arg](value^))
        return Self._join(rebind_var[Self.F.Out](mapped^), other^)

    def call_once(deinit self, var arg: Self.Arg) raises Self.Error -> Self.Out:
        """Transform once, consuming the callback and both pair elements.

        Args:
            arg: The native pair, consumed.

        Returns:
            The mapped pair with its untouched element transferred unchanged.

        Raises:
            The callback's exact error type.
        """
        return _map_pair[Self.Other, Self.first](self.function^, arg^)

    def call_mut(mut self, var arg: Self.Arg) raises Self.Error -> Self.Out:
        """Transform with exclusive access, retaining callback state for later calls.

        Args:
            arg: The native pair, consumed.

        Returns:
            The mapped pair with its untouched element transferred unchanged.

        Raises:
            The callback's exact error type.
        """
        comptime assert RepeatableUnary[Self.F], "pair mapping: a repeated call requires a shared or mutable Unary"
        var (value, other) = Self._parts(arg^)
        return Self._join(call_repeated(self.function, value^), other^)

    @staticmethod
    def _parts(var arg: Self.Arg) -> Tuple[Self.F.Arg, Self.Other]:
        comptime if Self.first:
            return arg^
        else:
            var inputs: Tuple[Self.Other, Self.F.Arg] = arg^
            var (other, value) = inputs^
            return (value^, other^)

    @staticmethod
    def _join(var mapped: Self.F.Out, var other: Self.Other) -> Self.Out:
        comptime if Self.first:
            return (mapped^, other^)
        else:
            return (other^, mapped^)

    def __call__(self, var arg: Self.Arg) raises Self.Error -> Self.Out:
        """Transform through a shared receiver, as `call` does.

        Args:
            arg: The native pair, consumed.

        Returns:
            The mapped pair with its untouched element transferred unchanged.

        Raises:
            The callback's exact error type.
        """
        return self.call(arg^)


# Preserve the existing internal type spelling for State, Writer and transport.
comptime _MapPair[F: UnaryContract & Movable & Deinitable, Other: Movable & Deinitable, first: Bool] = MappedPair[F, Other, first]


def _map_pair[Other: Movable & Deinitable, first: Bool, F: UnaryContract & Movable & Deinitable](
    var function: F, var pair: _MapPair[F, Other, first].Arg
) raises F.Error -> _MapPair[F, Other, first].Out:
    comptime Pair = _MapPair[F, Other, first]
    var (value, other) = Pair._parts(pair^)
    return Pair._join(call_once(function^, value^), other^)
