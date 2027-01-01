"""Eager carry/output scans over native finite sequences."""
from std.iter import Iterator
from std.traits.deinitable import is_trivially_deinitable
from std.utils import Variant
from std.builtin.rebind import rebind_var
from fp.callables._scan import _Carry, _ScanOutputs
from fp.callables.protocols import Binary, BinaryContract
from fp.callables.invoke import RepeatableBinary
from fp.iteration._callbacks import _binary_repeated
from fp.callables.native import _call_native_binary
from fp.iteration._advance import _next_optional, _output_list
from fp.iteration._terminal import _collect_list
from fp._internal.errors import _propagate_error
from fp._internal.loops import _indexed


@fieldwise_init
struct ScanLengthError(Copyable, Movable, Writable):
    """A `scan` length that is negative, missing or different from the input's; no callback has run.

    Examples:
        ```mojo
        if error.isa[ScanLengthError]():
            ref mismatch = error[ScanLengthError]
            return mismatch.expected - mismatch.actual
        ```

    See also:
        `docs/examples/scan_errors.mojo`
    """
    var expected: Int
    """The length the scan required."""
    var actual: Int
    """The length it was given; `-1` when no length was given."""


@fieldwise_init
struct ScanStepError[E: Movable & Deinitable](Movable, Copyable where conforms_to(E, Copyable)):
    """A `scan` step's error, kept distinct from a length error.

    A step that raises `StopIteration` is reported here too: it is a step error,
    not exhaustion.

    Examples:
        ```mojo
        def problem(var error: ScanError[Int]) -> Int:
            if error.isa[ScanLengthError]():
                ref mismatch = error[ScanLengthError]
                return mismatch.expected - mismatch.actual
            return error[ScanStepError[Int]].error
        ```

    See also:
        `docs/examples/scan_errors.mojo`

    Parameters:
        E: The step's error type.
    """
    var error: Self.E
    """The step's error, unchanged."""


comptime ScanError[E: Movable & Deinitable] = ScanLengthError if E == Never else Variant[ScanLengthError, ScanStepError[E]]
"""The error of `scan`: `ScanLengthError` alone for a pure step, otherwise a native `Variant` of it and `ScanStepError[E]`.

Examples:
    ```mojo
    def problem(var error: ScanError[Int]) -> Int:
        if error.isa[ScanLengthError]():
            ref mismatch = error[ScanLengthError]
            return mismatch.expected - mismatch.actual
        return error[ScanStepError[Int]].error
    ```

See also:
    `docs/examples/scan_errors.mojo`

Parameters:
    E: The step's error type; `Never` for a pure step.
"""


def _length_error[E: Movable & Deinitable](expected: Int, actual: Int) raises ScanError[E] -> Never:
    var failure = ScanLengthError(expected, actual)
    comptime guard E == Never else:
        raise ScanError[E](failure^)
    raise failure^


def _length[E: Movable & Deinitable, static_length: Int, no_input: Bool](
    actual: Int, length: Optional[Int]
) raises ScanError[E] -> Int:
    comptime assert static_length >= -1, "scan: static_length must be nonnegative or omitted"
    var count = actual
    if length:
        count = length.value()
        if count < 0:
            _length_error[E](0, count)
    elif no_input:
        comptime if static_length >= 0:
            count = static_length
        else:
            _length_error[E](0, -1)
    if not no_input and count != actual:
        _length_error[E](count, actual)
    comptime if static_length >= 0:
        if count != static_length:
            _length_error[E](static_length, count)
    return count


comptime _ScanInput[X: Movable & Deinitable, forward: Bool] = (
    type_of(iter(List[X]())) if forward else List[X]
)


def _scan_item[X: Movable & Deinitable, no_input: Bool, forward: Bool](
    mut xs: _ScanInput[X, forward]
) -> X:
    comptime if no_input:
        comptime assert X == Tuple[]
        return rebind_var[X](Tuple())
    elif forward:
        # The validated List has exactly one item per scheduled step.
        var item = _next_optional[X](xs)
        return item.take()
    else:
        return xs.pop()


# Infer the entire native result before constraining its carry/output shape.
# Mojo 1.2 crashes while inferring a Tuple pack inside a native return type.
# These bridges preserve that admitted R; the shared driver keeps Tuple[A, Y].
def _scan_plain[A: Movable & Deinitable, X: Movable & Deinitable,
                Y: Movable & Deinitable, R: Movable & Deinitable,
                F: def(var A, var X) -> R](
    var carry: A, var value: X, function: F
) -> Tuple[A, Y] where R == Tuple[A, Y]:
    return rebind_var[Tuple[A, Y]](function(carry^, value^))


# At O3 on Mojo 1.3 an out-of-line raising bridge can lose writes to an
# @always_inline step's owned capture with move-only inputs and outputs.
# Inline this native invocation only. The scheduler can still call _scan_step.
@inline(.always)
def _scan_raising[A: Movable & Deinitable, X: Movable & Deinitable,
                  Y: Movable & Deinitable, R: Movable & Deinitable,
                  E: Movable & Deinitable, F: def(var A, var X) raises E -> R](
    var carry: A, var value: X, function: F
) raises E -> Tuple[A, Y] where R == Tuple[A, Y]:
    comptime if E == Never:
        return rebind_var[Tuple[A, Y]](_call_native_binary[A, X, R, Never, F, True](function, carry^, value^))
    else:
        return rebind_var[Tuple[A, Y]](function(carry^, value^))


comptime _ScanState[A: Movable & Deinitable, Y: Movable & Deinitable] = _ScanOutputs[A, Y]


def _scan_step[A: Movable & Deinitable, X: Movable & Deinitable,
               Y: Movable & Deinitable, F: AnyType, E: Movable & Deinitable,
               fo: ImmOrigin, xo: MutOrigin, no_input: Bool, forward: Bool,
               apply: def(var A, var X, F) raises E thin -> Tuple[A, Y]](
    var state: _ScanState[A, Y], index: Int,
    context: Tuple[Pointer[F, fo], Pointer[_ScanInput[X, forward], xo]]
) raises E -> _ScanState[A, Y]:
    var value = _scan_item[X, no_input, forward](context[1][])
    var pair = apply(state.carry.take(), value^, context[0][])
    state.append(pair^)
    return state^


def _scan_inputs[A: Movable & Deinitable, X: Movable & Deinitable,
                 Y: Movable & Deinitable, F: AnyType, E: Movable & Deinitable,
                 apply: def(var A, var X, F) raises E thin -> Tuple[A, Y],
                 unroll: Int, static_length: Int, no_input: Bool, forward: Bool](
    function: F, var state: _ScanState[A, Y], var xs: _ScanInput[X, forward], count: Int
) raises E -> _ScanState[A, Y]:
    comptime C = Tuple[Pointer[F, origin_of(function)], Pointer[_ScanInput[X, forward], origin_of(xs)]]
    return _indexed[_ScanState[A, Y], C, E,
        _scan_step[A, X, Y, F, E, origin_of(function), origin_of(xs), no_input, forward, apply],
        unroll, static_length >= 0, 0, static_length](
        0, count, (Pointer(to=function), Pointer(to=xs)), state^)


def _scan[A: Movable & Deinitable, X: Movable & Deinitable,
          Y: Movable & Deinitable, F: AnyType, E: Movable & Deinitable,
          apply: def(var A, var X, F) raises E thin -> Tuple[A, Y],
          unroll: Int, static_length: Int, no_input: Bool = False](
    function: F, var initial: A, var xs: List[X], length: Optional[Int], reverse: Bool
) raises ScanError[E] -> Tuple[A, List[Y]]:
    var count = _length[E, static_length, no_input](len(xs), length)
    var outputs = _output_list[X, Y, E](xs, count=count)
    var state = _ScanState[A, Y](_Carry(initial^), outputs^)
    # On failure the owning iterator drops its unread suffix front to back.
    # Preserve the reversed List's last-to-first cleanup when observable.
    comptime preserve_drops = E != Never and not is_trivially_deinitable[X]
    var result: _ScanState[A, Y]
    try:
        if no_input or reverse or preserve_drops:
            if preserve_drops and not reverse:
                xs.reverse()
            result = _scan_inputs[A, X, Y, F, E, apply, unroll, static_length, no_input, False](
                function, state^, xs^, count)
        else:
            result = _scan_inputs[A, X, Y, F, E, apply, unroll, static_length, False, True](
                function, state^, iter(xs^), count)
    except error:
        comptime if E == Never:
            _propagate_error[ScanError[E]](error^)
        else:
            raise ScanError[E](ScanStepError[E](error^))
    if reverse:
        result.outputs.reverse()
    return result^.into_result()


def _scan_fixed[A: Movable & Deinitable, X: Movable & Deinitable,
                Y: Movable & Deinitable, F: Binary](
    var carry: A, var value: X, function: F
) raises F.Error -> Tuple[A, Y]:
    comptime assert F.First == A and F.Second == X and F.Out == Tuple[A, Y], "scan: the step must take (carry, element) and return (carry, output)"
    return rebind_var[Tuple[A, Y]](function.call(rebind_var[F.First](carry^), rebind_var[F.Second](value^)))


# Native conformance distinguishes pure and raising callbacks. Binary library
# callables infer Y from their exact result; an explicit Y remains available.
# Every facade shares length validation, movement, scheduling and cleanup.


def scan[A: Movable & Deinitable,
         X: Movable & Deinitable,
         Y: Movable & Deinitable,
         R: Movable & Deinitable,
         F: def(var A, var X) -> R,
         //,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, var xs: List[X], *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[Never] -> Tuple[A, List[Y]] where R == Tuple[A, Y]:
    """Thread a carry through a sequence, collecting one output per element.

    The step receives `(carry, element)` and returns `(next_carry, output)`;
    the carry and output may have different types, and neither is copied. The
    initial carry is not emitted (`fp.iteration.scan_left` emits snapshots
    instead). Empty input returns the initial carry and an empty list. An
    iterator input is collected into a `List` first, so it must be finite, and
    every pull finishes before the first step. With no input, give `length` or
    `static_length`; the step then receives `Tuple[]`. In reverse, running sums
    over `[1, 2, 3]` give the carry `6` and the outputs `[6, 5, 3]`. On failure
    the partial outputs, unused inputs and carry are destroyed.

    Examples:
        ```mojo
        var xs: List[Int] = [1, 2, 3]
        var result = scan(running_total, 0, xs^, reverse=True)
        print("scan:", result[0], result[1])
        ```

    See also:
        `docs/examples/control_flow.mojo`

    Parameters:
        A: The carry type.
        X: The element type.
        Y: The output type.
        R: The step result, constrained to the carry/output pair.
        F: The step's type: a plain function or a closure.
        unroll: How many steps each rolled iteration expands: `1`, the default,
            keeps a rolled loop, and `0` fully expands a scan of `static_length`.
        static_length: The input length, known when the program compiles; `-1`
            when it is not.

    Args:
        f: The step, borrowed.
        init: The first carry, consumed.
        xs: The elements, consumed.
        length: The input's length, checked against it; it does not truncate.
        reverse: Whether the steps run from the last element to the first. The
            outputs keep the positions of their inputs.

    Returns:
        The final carry and the outputs, in input order.

    Raises:
        `ScanLengthError` for a negative, missing or different length, before
        any step runs.
    """
    return _scan[A, X, Y, F, Never, _scan_plain[A, X, Y, R, F], unroll, static_length](
        f, init^, xs^, length, reverse)


def scan[A: Movable & Deinitable,
         X: Movable & Deinitable,
         Y: Movable & Deinitable,
         R: Movable & Deinitable,
         E: Movable & Deinitable,
         F: def(var A, var X) raises E -> R,
         //,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, var xs: List[X], *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[E] -> Tuple[A, List[Y]] where R == Tuple[A, Y]:
    """Scan a `List` with a raising step; its error arrives as `ScanStepError[E]`."""
    return _scan[A, X, Y, F, E, _scan_raising[A, X, Y, R, E, F], unroll, static_length](
        f, init^, xs^, length, reverse)


def scan[A: Movable & Deinitable,
         X: Movable & Deinitable,
         F: Binary,
         //,
         Y: Movable & Deinitable,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, var xs: List[X], *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[F.Error] -> Tuple[A, List[Y]] where F.First == A and F.Second == X and F.Out == Tuple[A, Y]:
    """Scan a `List` with a borrowed library step; infer output or select `scan[Y]`."""
    return _scan[A, X, Y, F, F.Error, _scan_fixed[A, X, Y, F], unroll, static_length](
        f, init^, xs^, length, reverse)


def scan[A: Movable & Deinitable,
         X: Movable & Deinitable,
         Y: Movable & Deinitable,
         R: Movable & Deinitable,
         I: Iterator,
         F: def(var A, var X) -> R,
         //,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, var xs: I, *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[Never] -> Tuple[A, List[Y]] where I.Element == X and R == Tuple[A, Y]:
    """Scan a finite iterator, collected into a `List` before the first step."""
    return _scan[A, X, Y, F, Never, _scan_plain[A, X, Y, R, F], unroll, static_length](
        f, init^, _collect_list[X, I](xs^), length, reverse)


def scan[A: Movable & Deinitable,
         X: Movable & Deinitable,
         Y: Movable & Deinitable,
         R: Movable & Deinitable,
         I: Iterator,
         E: Movable & Deinitable,
         F: def(var A, var X) raises E -> R,
         //,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, var xs: I, *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[E] -> Tuple[A, List[Y]] where I.Element == X and R == Tuple[A, Y]:
    """Scan a finite iterator with a raising step."""
    return _scan[A, X, Y, F, E, _scan_raising[A, X, Y, R, E, F], unroll, static_length](
        f, init^, _collect_list[X, I](xs^), length, reverse)


def scan[A: Movable & Deinitable,
         I: Iterator,
         F: Binary,
         //,
         Y: Movable & Deinitable,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, var xs: I, *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[F.Error] -> Tuple[A, List[Y]] where F.First == A and F.Second == I.Element and F.Out == Tuple[A, Y]:
    """Scan a finite iterator with a library `Binary` step."""
    return _scan[A, F.Second, Y, F, F.Error, _scan_fixed[A, F.Second, Y, F], unroll, static_length](
        f, init^, _collect_list[F.Second, I](xs^), length, reverse)


def scan[A: Movable & Deinitable,
         Y: Movable & Deinitable,
         R: Movable & Deinitable,
         F: def(var A, var Tuple[]) -> R,
         //,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[Never] -> Tuple[A, List[Y]] where R == Tuple[A, Y]:
    """Scan `length` times with no input; the step receives `Tuple[]`."""
    return _scan[A, Tuple[], Y, F, Never, _scan_plain[A, Tuple[], Y, R, F], unroll, static_length, True](
        f, init^, List[Tuple[]](), length, reverse)


def scan[A: Movable & Deinitable,
         Y: Movable & Deinitable,
         R: Movable & Deinitable,
         E: Movable & Deinitable,
         F: def(var A, var Tuple[]) raises E -> R,
         //,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[E] -> Tuple[A, List[Y]] where R == Tuple[A, Y]:
    """Scan `length` times with no input and a raising step."""
    return _scan[A, Tuple[], Y, F, E, _scan_raising[A, Tuple[], Y, R, E, F], unroll, static_length, True](
        f, init^, List[Tuple[]](), length, reverse)


def scan[A: Movable & Deinitable,
         F: Binary,
         //,
         Y: Movable & Deinitable,
         unroll: Int = 1,
         static_length: Int = -1](
    f: F, var init: A, *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[F.Error] -> Tuple[A, List[Y]] where F.First == A and F.Second == Tuple[] and F.Out == Tuple[A, Y]:
    """Scan `length` times with no input and a library `Binary` step."""
    return _scan[A, Tuple[], Y, F, F.Error, _scan_fixed[A, Tuple[], Y, F], unroll, static_length, True](
        f, init^, List[Tuple[]](), length, reverse)


def _scan_owned[A: Movable & Deinitable, X: Movable & Deinitable,
                Y: Movable & Deinitable, F: BinaryContract & Movable & Deinitable,
                unroll: Int, static_length: Int, no_input: Bool = False](
    var function: F, var initial: A, var xs: List[X], length: Optional[Int], reverse: Bool
) raises ScanError[F.Error] -> Tuple[A,List[Y]] where RepeatableBinary[F] and F.First == A and F.Second == X and F.Out == Tuple[A,Y]:
    # The existing driver owns validation, ordering and cleanup; the canonical
    # repeated bridge retains exclusive access without copying the callback.
    return _scan[A, X, Y, Pointer[F,origin_of(function)], F.Error,
        _binary_repeated[A,X,F,origin_of(function),Tuple[A,Y]],unroll,static_length,no_input](
        Pointer(to=function),initial^,xs^,length,reverse)


def scan[A: Movable & Deinitable, X: Movable & Deinitable, F: BinaryContract & Movable & Deinitable,
         //, Y: Movable & Deinitable, unroll: Int = 1, static_length: Int = -1](
    var f: F, var init: A, var xs: List[X], *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[F.Error] -> Tuple[A,List[Y]] where RepeatableBinary[F] and F.First == A and F.Second == X and F.Out == Tuple[A,Y]:
    """Scan with an owned repeatable library step over List input.

    Mutable invocation takes priority over shared invocation; consuming-only
    steps cannot repeat. Pass `mut_ref(step)` to retain its updated state.
    Named shared callbacks keep their borrowed overload. The owned callback is
    destroyed after success, failure, empty input or a length error.
    The List and carry are consumed; outputs retain input order, including in reverse.

    Parameters:
        A: The exact carry type, including origins.
        X: The exact input element type, including origins.
        F: A shared or mutable binary callback returning (carry, output).
        Y: The output type, inferred from F.Out or explicitly selected.
        unroll: Steps per rolled iteration; zero fully expands a static length.
        static_length: A compile-time input length, or -1 when unspecified.

    Args:
        f: The step owner, consumed without copying.
        init: The initial carry, consumed.
        xs: The input, consumed.
        length: The required length, checked before invoking any step.
        reverse: Whether to invoke steps from the last input to the first.

    Returns:
        The final carry and collected outputs; neither payload needs copying.

    Raises:
        ScanLengthError for an invalid length, or ScanStepError[F.Error] inside
        ScanError[F.Error] for the exact callback error, including StopIteration.
    """
    return _scan_owned[A,X,Y,F,unroll,static_length,False](f^,init^,xs^,length,reverse)


def scan[A: Movable & Deinitable, I: Iterator, F: BinaryContract & Movable & Deinitable,
         //, Y: Movable & Deinitable, unroll: Int = 1, static_length: Int = -1](
    var f: F, var init: A, var xs: I, *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[F.Error] -> Tuple[A,List[Y]] where RepeatableBinary[F] and F.First == A and F.Second == I.Element and F.Out == Tuple[A,Y]:
    """Scan with an owned repeatable library step over iterator input.

    Mutable invocation takes priority over shared invocation; consuming-only
    steps cannot repeat. Pass `mut_ref(step)` to retain its updated state.
    Named shared callbacks keep their borrowed overload. The owned callback is
    destroyed after success, failure, empty input or a length error.
    The finite iterator is collected before the first step or length validation.
    Outputs retain input positions, including in reverse.

    Parameters:
        A: The exact carry type, including origins.
        I: The finite native iterator type.
        F: A shared or mutable binary callback returning (carry, output).
        Y: The output type, inferred from F.Out or explicitly selected.
        unroll: Steps per rolled iteration; zero fully expands a static length.
        static_length: A compile-time input length, or -1 when unspecified.

    Args:
        f: The step owner, consumed without copying.
        init: The initial carry, consumed.
        xs: The input, consumed.
        length: The required length, checked before invoking any step.
        reverse: Whether to invoke steps from the last input to the first.

    Returns:
        The final carry and collected outputs; neither payload needs copying.

    Raises:
        ScanLengthError for an invalid length, or ScanStepError[F.Error] inside
        ScanError[F.Error] for the exact callback error, including StopIteration.
    """
    return _scan_owned[A,F.Second,Y,F,unroll,static_length,False](f^,init^,_collect_list[F.Second,I](xs^),length,reverse)


def scan[A: Movable & Deinitable, F: BinaryContract & Movable & Deinitable,
         //, Y: Movable & Deinitable, unroll: Int = 1, static_length: Int = -1](
    var f: F, var init: A, *, length: Optional[Int] = None, reverse: Bool = False
) raises ScanError[F.Error] -> Tuple[A,List[Y]] where RepeatableBinary[F] and F.First == A and F.Second == Tuple[] and F.Out == Tuple[A,Y]:
    """Scan with an owned repeatable library step and no input.

    Mutable invocation takes priority over shared invocation; consuming-only
    steps cannot repeat. Pass `mut_ref(step)` to retain its updated state.
    Named shared callbacks keep their borrowed overload. The owned callback is
    destroyed after success, failure, empty input or a length error.
    Give `length` or `static_length`. Each step receives `Tuple[]` as its input.
    In reverse, the collected outputs are reversed after all steps.

    Parameters:
        A: The exact carry type, including origins.
        F: A shared or mutable binary callback returning (carry, output).
        Y: The output type, inferred from F.Out or explicitly selected.
        unroll: Steps per rolled iteration; zero fully expands a static length.
        static_length: A compile-time input length, or -1 when unspecified.

    Args:
        f: The step owner, consumed without copying.
        init: The initial carry, consumed.
        length: The required length, checked before invoking any step.
        reverse: Whether to invoke steps from the last input to the first.

    Returns:
        The final carry and collected outputs; neither payload needs copying.

    Raises:
        ScanLengthError for an invalid length, or ScanStepError[F.Error] inside
        ScanError[F.Error] for the exact callback error, including StopIteration.
    """
    return _scan_owned[A,Tuple[],Y,F,unroll,static_length,True](f^,init^,List[Tuple[]](),length,reverse)
