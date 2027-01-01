"""Derived iterator combinators; callbacks and traversal keep canonical owners."""
from fp.algebra._admission import _CarrierCompatible
from fp.callables._identity import Identity as _Same
from fp._internal.errors import _CommonError, _ErrorCompatible

from fp.data._result import _ResultType
from fp.algebra.operations import _EntryError, _InferError
from fp.algebra._traversal import _FlattenAfter, _CompactAfter, _traverse_then, _Discard, _TraverseTap, _traverse_void, _traverse_as, _EffectVoid
from fp.callables.protocols import _ErrorProbe, _BorrowErrorProbe
from fp.callables._views import _UnaryViewable
from fp.callables.protocols import BorrowCallContract
from fp.callables.invoke import RepeatableBorrow

from std.builtin.rebind import downcast
from fp.callables.protocols import BorrowCallable, UnaryContract
from fp.callables.native import _Borrowing, _NativeBorrowRef, _NativeUnaryRef, NativeUnary, _NativeBorrow, _NativeOwnedArg
from fp.algebra.protocols import Functor, Applicative, Parallel
from fp.algebra.parallel import _ParOf
from fp.callables._transforms import _Fill, _Replace, _TupleWith, _ObserveOnce, _ObserveNative
from ._advance import _Source, _source, _OwnedElement as _ListElement
from .adapters import _Map, _FilterMap
from fp.callables._identity import Identity
from fp.algebra.instances import ListFamily, _InferredApplicative, _ViewTarget, _NativeFamily, _ViewFamily


def fill[U: Copyable & Deinitable, I: Movable & Deinitable, //, T: Movable & Deinitable = downcast[_Source[I].Element, Movable & Deinitable]](
    var value: U, var source: I
) -> _Map[T, U, _Source[I], _Fill[T, U]] where _Source[I].Element == T:
    """Copy value into every payload position. Evaluation is lazy; source and constant arguments are consumed.

    Parameters:
        U: The constant or result payload type; repeated constants must be Copyable.
        I: The native source type: an iterator at its current position or an owned iterable.
        T: The element type, including its native origins.

    Args:
        value: The constant, consumed and copied once per emitted payload.
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The source shape with a copy of value at each payload position; empty input stays empty.
    """
    return _Map[T, U, _Source[I], _Fill[T, U]](_Fill[T, U](value^), _source(source^), False)


def replace[T: Copyable & Equatable & Deinitable, I: Movable & Deinitable, //](
    var old: T, var new: T, var source: I
) -> _Map[T, T, _Source[I], _Replace[T]] where _Source[I].Element == T:
    """Replace equal payloads, moving unmatched values unchanged. Evaluation is lazy; source and constant arguments are consumed.

    Parameters:
        T: The element type, including its native origins.
        I: The native source type: an iterator at its current position or an owned iterable.

    Args:
        old: The value to compare against each payload, consumed.
        new: The replacement, consumed and copied only for matching payloads.
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The source shape with matching elements replaced and unmatched elements moved unchanged.
    """
    return _Map[T, T, _Source[I], _Replace[T]](_Replace[T](old^, new^), _source(source^), False)


def void[I: Movable & Deinitable, //, T: Movable & Deinitable = downcast[_Source[I].Element, Movable & Deinitable]](
    var source: I
) -> _Map[T, NoneType, _Source[I], _Fill[T, NoneType]] where _Source[I].Element == T:
    """Discard payloads while preserving their container shape. Evaluation is lazy; source and constant arguments are consumed.

    Parameters:
        I: The native source type: an iterator at its current position or an owned iterable.
        T: The element type, including its native origins.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The source shape with NoneType payloads; a lazy iterator is not drained.
    """
    return _Map[T, NoneType, _Source[I], _Fill[T, NoneType]](_Fill[T, NoneType](None), _source(source^), False)


def tuple_left[U: Copyable & Deinitable, I: Movable & Deinitable, //, T: Movable & Deinitable = downcast[_Source[I].Element, Movable & Deinitable]](
    var value: U, var source: I
) -> _Map[T, Tuple[U, T], _Source[I], _TupleWith[T, U, True]] where _Source[I].Element == T:
    """Pair each payload with a copy of value on the left. Evaluation is lazy; source and constant arguments are consumed.

    Parameters:
        U: The constant or result payload type; repeated constants must be Copyable.
        I: The native source type: an iterator at its current position or an owned iterable.
        T: The element type, including its native origins.

    Args:
        value: The constant, consumed and copied once per emitted payload.
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The source shape containing a copied constant followed by each original element.
    """
    return _Map[T, Tuple[U, T], _Source[I], _TupleWith[T, U, True]](_TupleWith[T, U, True](value^), _source(source^), False)


def tuple_right[U: Copyable & Deinitable, I: Movable & Deinitable, //, T: Movable & Deinitable = downcast[_Source[I].Element, Movable & Deinitable]](
    var value: U, var source: I
) -> _Map[T, Tuple[T, U], _Source[I], _TupleWith[T, U, False]] where _Source[I].Element == T:
    """Pair each payload with a copy of value on the right. Evaluation is lazy; source and constant arguments are consumed.

    Parameters:
        U: The constant or result payload type; repeated constants must be Copyable.
        I: The native source type: an iterator at its current position or an owned iterable.
        T: The element type, including its native origins.

    Args:
        value: The constant, consumed and copied once per emitted payload.
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The source shape containing each original element followed by a copied constant.
    """
    return _Map[T, Tuple[T, U], _Source[I], _TupleWith[T, U, False]](_TupleWith[T, U, False](value^), _source(source^), False)


def pair_with[P: AnyType, R: Movable & Deinitable, I: Movable & Deinitable, //, F: _Borrowing[P, R]](
    var source: I, var function: F
) -> _Map[downcast[P, Movable & Deinitable], Tuple[downcast[P, Movable & Deinitable], R], _Source[I], _ObserveNative[P, R, F, True]] where _Source[I].Element == downcast[P, Movable & Deinitable]:
    """Borrow each element and pair it with its projection. Calls run lazily; the callback and source are consumed.

    Parameters:
        P: The borrowed callback payload type, including its native origins.
        R: The native callback result type.
        I: The native source type: an iterator at its current position or an owned iterable.
        F: The callback type, retaining its receiver, captures and error contract.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The source shape containing each original element beside its borrowed projection.
    """
    return _Map[downcast[P, Movable & Deinitable], Tuple[downcast[P, Movable & Deinitable], R], _Source[I], _ObserveNative[P, R, F, True]](_ObserveNative[P, R, F, True](function^), _source(source^), False)


def pair_with[C: BorrowCallContract & Movable & Deinitable, I: Movable & Deinitable, //, T: Movable & Deinitable = downcast[C.Payload, Movable & Deinitable]](
    var source: I, var function: C
) -> _Map[T, Tuple[T, C.Result], _Source[I], _ObserveOnce[T, C, True]] where _Source[I].Element == T and C.Payload == T and C.Failure == Never and RepeatableBorrow[C]:
    """Borrow each element and pair it with its projection. Calls run lazily; the callback and source are consumed."""
    return _Map[T, Tuple[T, C.Result], _Source[I], _ObserveOnce[T, C, True]](_ObserveOnce[T, C, True](function^), _source(source^), False)


def tap_each[P: AnyType, R: Movable & Deinitable, I: Movable & Deinitable, //, F: _Borrowing[P, R]](
    var source: I, var function: F
) -> _Map[downcast[P, Movable & Deinitable], downcast[P, Movable & Deinitable], _Source[I], _ObserveNative[P, R, F, False]] where _Source[I].Element == downcast[P, Movable & Deinitable]:
    """Borrow each element and inspect it without changing it. Calls run lazily; the callback and source are consumed.

    Parameters:
        P: The borrowed callback payload type, including its native origins.
        R: The native callback result type.
        I: The native source type: an iterator at its current position or an owned iterable.
        F: The callback type, retaining its receiver, captures and error contract.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The original elements after inspection; callback results are discarded.
    """
    return _Map[downcast[P, Movable & Deinitable], downcast[P, Movable & Deinitable], _Source[I], _ObserveNative[P, R, F, False]](_ObserveNative[P, R, F, False](function^), _source(source^), False)


def tap_each[C: BorrowCallContract & Movable & Deinitable, I: Movable & Deinitable, //, T: Movable & Deinitable = downcast[C.Payload, Movable & Deinitable]](
    var source: I, var function: C
) -> _Map[T, T, _Source[I], _ObserveOnce[T, C, False]] where _Source[I].Element == T and C.Payload == T and C.Failure == Never and RepeatableBorrow[C]:
    """Borrow each element and inspect it without changing it. Calls run lazily; the callback and source are consumed."""
    return _Map[T, T, _Source[I], _ObserveOnce[T, C, False]](_ObserveOnce[T, C, False](function^), _source(source^), False)


def compact[I: Movable & Deinitable, //, T: Movable & Deinitable = _ListElement[downcast[_Source[I].Element, Movable & Deinitable]]](
    var source: I
) -> _FilterMap[Optional[T], T, _Source[I], Identity[Optional[T]]] where _Source[I].Element == Optional[T]:
    """Lazily unwrap present Optional elements and discard absent ones.

    Parameters:
        I: The native source type: an iterator at its current position or an owned iterable.
        T: The element type, including its native origins.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The carrier of unwrapped present Optional payloads, in source order.
    """
    return _FilterMap[Optional[T], T, _Source[I], Identity[Optional[T]]](Identity[Optional[T]](), _source(source^), False)


def traverse[V: Movable & Deinitable, F: UnaryContract & Movable & Deinitable, //, G: Applicative = _InferredApplicative[F.Out]](
    var source: V, var function: F
) raises G.CollectError[V, F] -> G.Collected[V, F] where G.CollectCompatible[V, F]:
    """Consume a source into an effect containing a List, stopping according to G.

    Examples:
        ```mojo
        var all_values: List[String] = ["10", "11"]
        var gathered = traverse(all_values^, chain)
        assert_equal(gathered^.raise_on_err(), ["accepted: 10", "accepted: 11"])
        ```

    See also:
        `docs/examples/kleisli.mojo`

    Parameters:
        V: The consumed source or carrier type.
        F: The callback type, retaining its receiver, captures and error contract.
        G: The target Applicative family; it determines effect sequencing and failure. Defaults to the family of the callback's result.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The target effect containing transformed payloads; Iter and direct calls gather a List.

    Raises:
        The first native error from the callback or effect family. Stored failures follow the target effect.
    """
    return G.collect(function^, source^)


def sequence[V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[downcast[_Source[V].Element, Movable & Deinitable]]](var source: V
) raises G.CollectError[V, Identity[downcast[_Source[V].Element, Movable & Deinitable]]] -> G.Collected[V, Identity[downcast[_Source[V].Element, Movable & Deinitable]]] where G.CollectCompatible[V, Identity[downcast[_Source[V].Element, Movable & Deinitable]]]:
    """Consume effects into one effect containing a List, stopping according to G.

    Parameters:
        V: The consumed source or carrier type.
        G: The target Applicative family; it determines effect sequencing and failure. Defaults to the family of the source's elements.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The target effect containing unwrapped payloads; Iter and direct calls gather a List.

    Raises:
        A native error from sequencing the effects. Stored failures follow the target effect.
    """
    return G.collect(Identity[downcast[_Source[V].Element, Movable & Deinitable]](), source^)



def par_traverse[V: Movable & Deinitable, F: UnaryContract & Movable & Deinitable, //, I: Functor = _NativeFamily[F.Out]](
    var source: V, var function: F
) raises _ParOf[I].CollectError[V, F] -> _ParOf[I].Collected[V, F] where conforms_to(I, Parallel) and _ParOf[I].CollectCompatible[V, F]:
    """Consume a source into an effect containing a List, running the effects concurrently: `traverse` with `I.Par`.

    For `Async[E]`, each element's IO runs as a child fiber of the running
    fiber, with `fp.algebra.par_traverse`'s failure and cancellation contract.
    Callbacks run in source order and results keep it.

    Parameters:
        V: The consumed source or carrier type.
        F: The callback type, retaining its receiver, captures and error contract.
        I: A family with `Parallel`, such as `Async[E]` or `OptionalT[Async[E]]`; defaults to the family of the callback's result.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The target effect containing transformed payloads in a List.

    Raises:
        The exact callback or family error; Never for `Async[E]`, whose errors are the IO's failure.
    """
    return _ParOf[I].collect(function^, source^)


def par_sequence[V: Movable & Deinitable, //, I: Functor = _NativeFamily[downcast[_Source[V].Element, Movable & Deinitable]]](var source: V
) raises _ParOf[I].CollectError[V, Identity[downcast[_Source[V].Element, Movable & Deinitable]]] -> _ParOf[I].Collected[V, Identity[downcast[_Source[V].Element, Movable & Deinitable]]] where conforms_to(I, Parallel) and _ParOf[I].CollectCompatible[V, Identity[downcast[_Source[V].Element, Movable & Deinitable]]]:
    """Consume effects into one effect containing a List, running them concurrently: `sequence` with `I.Par`.

    Parameters:
        V: The consumed source or carrier type.
        I: A family with `Parallel`; defaults to the family of the source's elements.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The target effect containing unwrapped payloads in a List.

    Raises:
        Any error the family adds; Never for `Async[E]`.
    """
    return _ParOf[I].collect(Identity[downcast[_Source[V].Element, Movable & Deinitable]](), source^)


# --- traversal conveniences (generated) ---
# Generated by scripts/generate_traversal_syntax.py; execution stays in algebra._traversal and families.

def traverse_void[V: Movable & Deinitable, F: UnaryContract & Movable & Deinitable, //, G: Applicative = _InferredApplicative[F.Out], X: AnyType = _InferError](var source: V, var function: F) raises _EntryError[X, G._LoopError[V, F, _Discard[G.Element[F.Out]]]] -> G._Looped[V, F, _Discard[G.Element[F.Out]]] where _Source[V].Element == F.Arg and _CarrierCompatible[G, F.Out] and G._LoopCompatible[V, F, _Discard[G.Element[F.Out]]]:
    """Traverse effects without retaining successful outputs.

    Parameters:
        V: The consumed source or carrier type.
        F: The callback type, retaining its receiver, captures and error contract.
        G: The target Applicative family; it determines effect sequencing and failure.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The target effect of NoneType, without an output collection. Target failures follow the effect.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_void[V, F, G, _EntryError[X, G._LoopError[V, F, _Discard[G.Element[F.Out]]]]](function^, source^)

def traverse_void[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], F: def(var A) -> R = def(var A) -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, G._LoopError[V, _NativeUnaryRef[A, R, Never, F, False, o], _Discard[G.Element[_NativeUnaryRef[A, R, Never, F, False, o].Out]]]] -> G._Looped[V, _NativeUnaryRef[A, R, Never, F, False, o], _Discard[G.Element[_NativeUnaryRef[A, R, Never, F, False, o].Out]]] where downcast[_Source[V].Element, Movable & Deinitable] == A and _CarrierCompatible[G, R] and G._LoopCompatible[V, _NativeUnaryRef[A, R, Never, F, False, o], _Discard[G.Element[_NativeUnaryRef[A, R, Never, F, False, o].Out]]]:
    """Traverse effects without retaining successful outputs."""
    return _traverse_void[V, _NativeUnaryRef[A, R, Never, F, False, o], G, _EntryError[X, G._LoopError[V, _NativeUnaryRef[A, R, Never, F, False, o], _Discard[G.Element[_NativeUnaryRef[A, R, Never, F, False, o].Out]]]]](_NativeUnaryRef[A, R, Never, F, False, o](Pointer(to=function)), source^)

def traverse_void[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], E: Movable & Deinitable = Never, F: def(var A) raises E -> R = def(var A) raises E -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, G._LoopError[V, _ErrorProbe[A, R, E], _Discard[G.Element[_ErrorProbe[A, R, E].Out]]]] -> G._Looped[V, _NativeUnaryRef[A, R, E, F, True, o], _Discard[G.Element[_NativeUnaryRef[A, R, E, F, True, o].Out]]] where downcast[_Source[V].Element, Movable & Deinitable] == A and _CarrierCompatible[G, R] and G._LoopCompatible[V, _NativeUnaryRef[A, R, E, F, True, o], _Discard[G.Element[_NativeUnaryRef[A, R, E, F, True, o].Out]]]:
    """Traverse effects without retaining successful outputs."""
    comptime assert _EntryError[X, G._LoopError[V, _NativeUnaryRef[A, R, E, F, True, o], _Discard[G.Element[_NativeUnaryRef[A, R, E, F, True, o].Out]]]] == _EntryError[X, G._LoopError[V, _ErrorProbe[A, R, E], _Discard[G.Element[_ErrorProbe[A, R, E].Out]]]]
    return _traverse_void[V, _NativeUnaryRef[A, R, E, F, True, o], G, _EntryError[X, G._LoopError[V, _ErrorProbe[A, R, E], _Discard[G.Element[_ErrorProbe[A, R, E].Out]]]]](_NativeUnaryRef[A, R, E, F, True, o](Pointer(to=function)), source^)

def traverse_void[R: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _EntryError[X, G._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]] -> G._Looped[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]] where not conforms_to(R, RegisterPassable) and _CarrierCompatible[G, R] and G._LoopCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]:
    """Traverse effects without retaining successful outputs."""
    return _traverse_void[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], G, _EntryError[X, G._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^)

def traverse_void[R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _EntryError[X, G._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]] -> G._Looped[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]] where True and _CarrierCompatible[G, R] and G._LoopCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]:
    """Traverse effects without retaining successful outputs."""
    return _traverse_void[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], G, _EntryError[X, G._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^)

def traverse_void[R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) raises E thin -> R) raises _EntryError[X, G._LoopError[V, _ErrorProbe[NoneType, R, E], _Discard[G.Element[_ErrorProbe[NoneType, R, E].Out]]]] -> G._Looped[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True].Out]]] where True and _CarrierCompatible[G, R] and G._LoopCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True].Out]]]:
    """Traverse effects without retaining successful outputs."""
    comptime assert _EntryError[X, G._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _Discard[G.Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True].Out]]]] == _EntryError[X, G._LoopError[V, _ErrorProbe[NoneType, R, E], _Discard[G.Element[_ErrorProbe[NoneType, R, E].Out]]]]
    return _traverse_void[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], G, _EntryError[X, G._LoopError[V, _ErrorProbe[NoneType, R, E], _Discard[G.Element[_ErrorProbe[NoneType, R, E].Out]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True](function), source^)

def traverse_tap[V: Movable & Deinitable, C: BorrowCallContract & Movable & Deinitable, //, G: Applicative = _InferredApplicative[C.Result], X: AnyType = _InferError](var source: V, var function: C) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C]]] -> G.Collected[V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C]] where _Source[V].Element == downcast[C.Payload, Movable & Deinitable] and _CarrierCompatible[G, C.Result] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C]]:
    """Traverse effects and retain the original payloads on success.

    Parameters:
        V: The consumed source or carrier type.
        C: The borrowing library callback type.
        G: The target Applicative family; it determines effect sequencing and failure.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The target effect containing the original payloads, gathered in a List.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C]]]](_TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C](function^), source^)

def traverse_tap[P: AnyType, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], F: def(P) -> R = def(P) -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o]]]] -> G.Collected[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o]]] where _Source[V].Element == P and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o]]]:
    """Traverse effects and retain the original payloads on success."""
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o]], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o]](_NativeBorrowRef[P, R, Never, F, False, o](Pointer(to=function))), source^)

def traverse_tap[P: AnyType, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], E: Movable & Deinitable = Never, F: def(P) raises E -> R = def(P) raises E -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E]]]] -> G.Collected[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o]]] where _Source[V].Element == P and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o]]]:
    """Traverse effects and retain the original payloads on success."""
    comptime assert _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o]]]] == _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E]]]]
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o]], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o]](_NativeBorrowRef[P, R, E, F, True, o](Pointer(to=function))), source^)

def traverse_tap[R: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(_Source[V].Element) thin -> R) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]]]] -> G.Collected[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]]] where not conforms_to(_Source[V].Element, TrivialRegisterPassable) and not conforms_to(R, RegisterPassable) and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]]]:
    """Traverse effects and retain the original payloads on success."""
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]](_NativeBorrow[_Source[V].Element, R, Never, type_of(function), False](function)), source^)

def traverse_tap[R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(_Source[V].Element) thin -> R) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]]]] -> G.Collected[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]]] where not conforms_to(_Source[V].Element, TrivialRegisterPassable) and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]]]:
    """Traverse effects and retain the original payloads on success."""
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False]](_NativeBorrow[_Source[V].Element, R, Never, type_of(function), False](function)), source^)

def traverse_tap[FP0: TrivialRegisterPassable, R: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(FP0) thin -> R) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]]]] -> G.Collected[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]]] where FP0 == _Source[V].Element and not conforms_to(R, RegisterPassable) and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]]]:
    """Traverse effects and retain the original payloads on success."""
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]](_NativeBorrow[FP0, R, Never, type_of(function), False](function)), source^)

def traverse_tap[FP0: TrivialRegisterPassable, R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(FP0) thin -> R) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]]]] -> G.Collected[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]]] where FP0 == _Source[V].Element and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]]]:
    """Traverse effects and retain the original payloads on success."""
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False]](_NativeBorrow[FP0, R, Never, type_of(function), False](function)), source^)

def traverse_tap[R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(_Source[V].Element) raises E thin -> R) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E]]]] -> G.Collected[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True]]] where not conforms_to(_Source[V].Element, TrivialRegisterPassable) and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True]]]:
    """Traverse effects and retain the original payloads on success."""
    comptime assert _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True]]]] == _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E]]]]
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True]], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True]](_NativeBorrow[_Source[V].Element, R, E, type_of(function), True](function)), source^)

def traverse_tap[FP0: TrivialRegisterPassable, R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(FP0) raises E thin -> R) raises _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E]]]] -> G.Collected[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True]]] where FP0 == _Source[V].Element and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True]]]:
    """Traverse effects and retain the original payloads on success."""
    comptime assert _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True]]]] == _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E]]]]
    return _traverse_as[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True]], _EntryError[X, G.CollectError[V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True]](_NativeBorrow[FP0, R, E, type_of(function), True](function)), source^)

def sequence_void[V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[downcast[_Source[V].Element, Movable & Deinitable]], X: AnyType = _InferError](var source: V) raises _EntryError[X, G._LoopError[V, _Same[downcast[_Source[V].Element, Movable & Deinitable]], _Discard[G.Element[_Same[downcast[_Source[V].Element, Movable & Deinitable]].Out]]]] -> G._Looped[V, _Same[downcast[_Source[V].Element, Movable & Deinitable]], _Discard[G.Element[_Same[downcast[_Source[V].Element, Movable & Deinitable]].Out]]] where _Source[V].Element == downcast[_Source[V].Element, Movable & Deinitable] and _CarrierCompatible[G, _Same[downcast[_Source[V].Element, Movable & Deinitable]].Out] and G._LoopCompatible[V, _Same[downcast[_Source[V].Element, Movable & Deinitable]], _Discard[G.Element[_Same[downcast[_Source[V].Element, Movable & Deinitable]].Out]]]:
    """Traverse effects without retaining successful outputs.

    Parameters:
        V: The consumed source or carrier type.
        G: The target Applicative family; it determines effect sequencing and failure.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The target effect of NoneType; existing source errors stay inside the target effect.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_void[V, _Same[downcast[_Source[V].Element, Movable & Deinitable]], G, _EntryError[X, G._LoopError[V, _Same[downcast[_Source[V].Element, Movable & Deinitable]], _Discard[G.Element[_Same[downcast[_Source[V].Element, Movable & Deinitable]].Out]]]]](_Same[downcast[_Source[V].Element, Movable & Deinitable]](), source^)

def flat_traverse[V: Movable & Deinitable, F: UnaryContract & Movable & Deinitable, //, G: Applicative = _InferredApplicative[F.Out], X: AnyType = _InferError](var source: V, var function: F) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, F], G.MapError[ListFamily.Traversed[G, V, F], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, F], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]] where _Source[V].Element == F.Arg and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, F], G.MapError[ListFamily.Traversed[G, V, F], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]]]], ListFamily.TraverseError[G, V, F]] and G.Element[F.Out] == List[_ListElement[G.Element[F.Out]]] and _CarrierCompatible[G, F.Out] and ListFamily.TargetCompatible[G, V, F]:
    """Traverse effects and flatten one source-family layer inside the effect.

    Parameters:
        V: The consumed source or carrier type.
        F: The callback type, retaining its receiver, captures and error contract.
        G: The target Applicative family; it determines effect sequencing and failure.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The target effect containing the flattened source shape. The callback produces a target effect of the same source family.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_then[ListFamily, G, V, F, _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, F], G.MapError[ListFamily.Traversed[G, V, F], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]]]]](function^, source^, _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]())

def flat_traverse[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], F: def(var A) -> R = def(var A) -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], G.MapError[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]] where downcast[_Source[V].Element, Movable & Deinitable] == A and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], G.MapError[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]]]], ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]] and G.Element[R] == List[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]:
    """Traverse effects and flatten one source-family layer inside the effect."""
    return _traverse_then[ListFamily, G, V, _NativeUnaryRef[A, R, Never, F, False, o], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], G.MapError[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]]]]](_NativeUnaryRef[A, R, Never, F, False, o](Pointer(to=function)), source^, _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]())

def flat_traverse[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], E: Movable & Deinitable = Never, F: def(var A) raises E -> R = def(var A) raises E -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[A, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]]]]] where downcast[_Source[V].Element, Movable & Deinitable] == A and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[A, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]]]]]]], ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, E, F, True, o]]] and G.Element[R] == List[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _NativeUnaryRef[A, R, E, F, True, o]]:
    """Traverse effects and flatten one source-family layer inside the effect."""
    comptime assert _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, E, F, True, o]], G.MapError[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]]]]]]] == _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[A, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]]]]]]]
    return _traverse_then[ListFamily, G, V, _NativeUnaryRef[A, R, E, F, True, o], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[A, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]]]]]]]](_NativeUnaryRef[A, R, E, F, True, o](Pointer(to=function)), source^, _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]]]]())

def flat_traverse[R: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]] where not conforms_to(R, RegisterPassable) and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]], ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]] and G.Element[R] == List[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]:
    """Traverse effects and flatten one source-family layer inside the effect."""
    return _traverse_then[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^, _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]())

def flat_traverse[R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]] where True and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]], ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]] and G.Element[R] == List[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]:
    """Traverse effects and flatten one source-family layer inside the effect."""
    return _traverse_then[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^, _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]())

def flat_traverse[R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) raises E thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[NoneType, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]]]] where True and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[NoneType, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]]]]]]], ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]] and G.Element[R] == List[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]:
    """Traverse effects and flatten one source-family layer inside the effect."""
    comptime assert _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]]]]]] == _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[NoneType, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]]]]]]]
    return _traverse_then[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[NoneType, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]]]]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True](function), source^, _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]]]())

def flat_sequence[V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[downcast[_Source[V].Element, Movable & Deinitable]], X: AnyType = _InferError](var source: V) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], G.MapError[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]] where _Source[V].Element == downcast[_Source[V].Element, Movable & Deinitable] and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], G.MapError[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]]]], ListFamily.TraverseError[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]] and G.Element[_Same[downcast[_Source[V].Element, Movable & Deinitable]].Out] == List[_ListElement[G.Element[_Same[downcast[_Source[V].Element, Movable & Deinitable]].Out]]] and _CarrierCompatible[G, _Same[downcast[_Source[V].Element, Movable & Deinitable]].Out] and ListFamily.TargetCompatible[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]:
    """Traverse effects and flatten one source-family layer inside the effect.

    Parameters:
        V: The consumed source or carrier type.
        G: The target Applicative family; it determines effect sequencing and failure.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The target effect containing the source shape after sequencing effects and flattening one source-family layer.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_then[ListFamily, G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], G.MapError[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]]]]](_Same[downcast[_Source[V].Element, Movable & Deinitable]](), source^, _FlattenAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]())

def traverse_filter[V: Movable & Deinitable, F: UnaryContract & Movable & Deinitable, //, G: Applicative = _InferredApplicative[F.Out], X: AnyType = _InferError](var source: V, var function: F) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, F], G.MapError[ListFamily.Traversed[G, V, F], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, F], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]] where _Source[V].Element == F.Arg and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, F], G.MapError[ListFamily.Traversed[G, V, F], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]]]], ListFamily.TraverseError[G, V, F]] and G.Element[F.Out] == Optional[_ListElement[G.Element[F.Out]]] and _CarrierCompatible[G, F.Out] and ListFamily.TargetCompatible[G, V, F]:
    """Traverse effects and retain present Optional payloads inside the effect.

    Parameters:
        V: The consumed source or carrier type.
        F: The callback type, retaining its receiver, captures and error contract.
        G: The target Applicative family; it determines effect sequencing and failure.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The target effect containing present Optional results in source shape; absence discards an element and target failure follows the effect.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_then[ListFamily, G, V, F, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, F], G.MapError[ListFamily.Traversed[G, V, F], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]]]]](function^, source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, F]]]())

def traverse_filter[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], F: def(var A) -> R = def(var A) -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], G.MapError[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]] where downcast[_Source[V].Element, Movable & Deinitable] == A and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], G.MapError[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]]]], ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]] and G.Element[R] == Optional[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]:
    """Traverse effects and retain present Optional payloads inside the effect."""
    return _traverse_then[ListFamily, G, V, _NativeUnaryRef[A, R, Never, F, False, o], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], G.MapError[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]]]]](_NativeUnaryRef[A, R, Never, F, False, o](Pointer(to=function)), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, Never, F, False, o]]]]())

def traverse_filter[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], E: Movable & Deinitable = Never, F: def(var A) raises E -> R = def(var A) raises E -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[A, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]]]]] where downcast[_Source[V].Element, Movable & Deinitable] == A and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[A, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]]]]]]], ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, E, F, True, o]]] and G.Element[R] == Optional[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _NativeUnaryRef[A, R, E, F, True, o]]:
    """Traverse effects and retain present Optional payloads inside the effect."""
    comptime assert _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _NativeUnaryRef[A, R, E, F, True, o]], G.MapError[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]]]]]]] == _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[A, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]]]]]]]
    return _traverse_then[ListFamily, G, V, _NativeUnaryRef[A, R, E, F, True, o], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[A, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[A, R, E]]]]]]]](_NativeUnaryRef[A, R, E, F, True, o](Pointer(to=function)), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _NativeUnaryRef[A, R, E, F, True, o]]]]())

def traverse_filter[R: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]] where not conforms_to(R, RegisterPassable) and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]], ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]] and G.Element[R] == Optional[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]:
    """Traverse effects and retain present Optional payloads inside the effect."""
    return _traverse_then[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]())

def traverse_filter[R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]] where True and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]], ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]] and G.Element[R] == Optional[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]:
    """Traverse effects and retain present Optional payloads inside the effect."""
    return _traverse_then[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]]]())

def traverse_filter[R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) raises E thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[NoneType, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]]]] where True and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[NoneType, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]]]]]]], ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]] and G.Element[R] == Optional[_ListElement[G.Element[R]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]:
    """Traverse effects and retain present Optional payloads inside the effect."""
    comptime assert _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]], G.MapError[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]]]]]] == _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[NoneType, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]]]]]]]
    return _traverse_then[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _ErrorProbe[NoneType, R, E]], G.MapError[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _ErrorProbe[NoneType, R, E]]]]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True](function), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]]]())

def filter_effect[V: Movable & Deinitable, C: BorrowCallContract & Movable & Deinitable, //, G: Applicative = _InferredApplicative[C.Result], X: AnyType = _InferError](var source: V, var function: C) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]]]]] where _Source[V].Element == downcast[C.Payload, Movable & Deinitable] and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]]] and G.Element[C.Result] == Bool and G.Element[_TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True].Out]]] and _CarrierCompatible[G, C.Result] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate.

    Parameters:
        V: The consumed source or carrier type.
        C: The borrowing library callback type.
        G: The target Applicative family; it determines effect sequencing and failure.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The target effect containing original elements whose effectful Bool predicate succeeds with True; False discards an element and target failure follows the effect.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]]]]]]]](_TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True](function^), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[C.Payload, Movable & Deinitable], G, C, True]]]]())

def filter_effect[P: AnyType, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], F: def(P) -> R = def(P) -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]]]]] where _Source[V].Element == P and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]]] and G.Element[R] == Bool and G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True].Out]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate."""
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]]]]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True](_NativeBorrowRef[P, R, Never, F, False, o](Pointer(to=function))), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, Never, F, False, o], True]]]]())

def filter_effect[P: AnyType, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], E: Movable & Deinitable = Never, F: def(P) raises E -> R = def(P) raises E -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]]]]] where _Source[V].Element == P and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]]] and G.Element[R] == Bool and G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True].Out]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate."""
    comptime assert _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]]]]]]] == _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]]]]]]]
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[P, R, E], True]]]]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True](_NativeBorrowRef[P, R, E, F, True, o](Pointer(to=function))), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrowRef[P, R, E, F, True, o], True]]]]())

def filter_effect[R: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(_Source[V].Element) thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]] where not conforms_to(_Source[V].Element, TrivialRegisterPassable) and not conforms_to(R, RegisterPassable) and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]] and G.Element[R] == Bool and G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True].Out]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate."""
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True](_NativeBorrow[_Source[V].Element, R, Never, type_of(function), False](function)), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]())

def filter_effect[R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(_Source[V].Element) thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]] where not conforms_to(_Source[V].Element, TrivialRegisterPassable) and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]] and G.Element[R] == Bool and G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True].Out]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate."""
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True](_NativeBorrow[_Source[V].Element, R, Never, type_of(function), False](function)), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, Never, type_of(function), False], True]]]]())

def filter_effect[FP0: TrivialRegisterPassable, R: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(FP0) thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]] where FP0 == _Source[V].Element and not conforms_to(R, RegisterPassable) and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]] and G.Element[R] == Bool and G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True].Out]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate."""
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True](_NativeBorrow[FP0, R, Never, type_of(function), False](function)), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]())

def filter_effect[FP0: TrivialRegisterPassable, R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(FP0) thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]] where FP0 == _Source[V].Element and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]] and G.Element[R] == Bool and G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True].Out]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate."""
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True](_NativeBorrow[FP0, R, Never, type_of(function), False](function)), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, Never, type_of(function), False], True]]]]())

def filter_effect[R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(_Source[V].Element) raises E thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]]]]] where not conforms_to(_Source[V].Element, TrivialRegisterPassable) and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]]] and G.Element[R] == Bool and G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True].Out]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate."""
    comptime assert _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]]]]]]] == _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]]]]]]]
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]]]]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True](_NativeBorrow[_Source[V].Element, R, E, type_of(function), True](function)), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[_Source[V].Element, R, E, type_of(function), True], True]]]]())

def filter_effect[FP0: TrivialRegisterPassable, R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], X: AnyType = _InferError](var source: V, function: def(FP0) raises E thin -> R) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]]]]] where FP0 == _Source[V].Element and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]]]]]]], ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]]] and G.Element[R] == Bool and G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True].Out] == Optional[_ListElement[G.Element[_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True].Out]]] and _CarrierCompatible[G, R] and ListFamily.TargetCompatible[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]]:
    """Retain elements accepted by an effectful borrowing Bool predicate."""
    comptime assert _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]]]]]]] == _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]]]]]]]
    return _traverse_then[ListFamily, G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], G.MapError[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _BorrowErrorProbe[NoneType, R, E], True]]]]]]]](_TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True](_NativeBorrow[FP0, R, E, type_of(function), True](function)), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _TraverseTap[downcast[_Source[V].Element, Movable & Deinitable], G, _NativeBorrow[FP0, R, E, type_of(function), True], True]]]]())

def sequence_filter[V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[downcast[_Source[V].Element, Movable & Deinitable]], X: AnyType = _InferError](var source: V) raises _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], G.MapError[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]]]] -> G.Mapped[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]] where _Source[V].Element == downcast[_Source[V].Element, Movable & Deinitable] and _ErrorCompatible[_EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], G.MapError[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]]]], ListFamily.TraverseError[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]] and G.Element[_Same[downcast[_Source[V].Element, Movable & Deinitable]].Out] == Optional[_ListElement[G.Element[_Same[downcast[_Source[V].Element, Movable & Deinitable]].Out]]] and _CarrierCompatible[G, _Same[downcast[_Source[V].Element, Movable & Deinitable]].Out] and ListFamily.TargetCompatible[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]:
    """Traverse effects and retain present Optional payloads inside the effect.

    Parameters:
        V: The consumed source or carrier type.
        G: The target Applicative family; it determines effect sequencing and failure.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.

    Returns:
        The target effect containing present Optional payloads in source shape, using identity traverse_filter; effect failure remains distinct from discarded absence.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_then[ListFamily, G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]], _EntryError[X, _CommonError[ListFamily.TraverseError[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], G.MapError[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]], _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]]]]](_Same[downcast[_Source[V].Element, Movable & Deinitable]](), source^, _CompactAfter[ListFamily, G.Element[ListFamily.Traversed[G, V, _Same[downcast[_Source[V].Element, Movable & Deinitable]]]]]())

def traverse[F: _UnaryViewable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _ViewTarget[F, o]](var source: V, ref[o] function: F) raises G.CollectError[V, F._View[o]] -> G.Collected[V, F._View[o]] where _Source[V].Element == F._View[o].Arg and G.CollectCompatible[V, F._View[o]]:
    """Traverse with a view callback using the target family's collector.

    Parameters:
        F: The callback type, retaining its receiver, captures and error contract.
        o: The origin of the borrowed native callback.
        V: The consumed source or carrier type.
        G: The target Applicative family; it determines effect sequencing and failure.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, borrowed in place; calls follow the operation's evaluation order.

    Returns:
        The target effect containing transformed payloads; Iter and direct calls gather a List.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    comptime assert G.CollectError[V, F._View[o]] == G.CollectError[V, F._View[o]]
    return _traverse_as[ListFamily, G, V, F._View[o], G.CollectError[V, F._View[o]]](function._unary_view(), source^)

def traverse[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], F: def(var A) -> R = def(var A) -> R](var source: V, ref[o] function: F) raises G.CollectError[V, _ErrorProbe[A, R, Never]] -> G.Collected[V, _NativeUnaryRef[A, R, Never, F, False, o]] where downcast[_Source[V].Element, Movable & Deinitable] == A and G.CollectCompatible[V, _NativeUnaryRef[A, R, Never, F, False, o]]:
    """Traverse with a closure callback using the target family's collector."""
    comptime assert G.CollectError[V, _NativeUnaryRef[A, R, Never, F, False, o]] == G.CollectError[V, _ErrorProbe[A, R, Never]]
    return _traverse_as[ListFamily, G, V, _NativeUnaryRef[A, R, Never, F, False, o], G.CollectError[V, _ErrorProbe[A, R, Never]]](_NativeUnaryRef[A, R, Never, F, False, o](Pointer(to=function)), source^)

def traverse[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R], E: Movable & Deinitable = Never, F: def(var A) raises E -> R = def(var A) raises E -> R](var source: V, ref[o] function: F) raises G.CollectError[V, _ErrorProbe[A, R, E]] -> G.Collected[V, _NativeUnaryRef[A, R, E, F, True, o]] where downcast[_Source[V].Element, Movable & Deinitable] == A and G.CollectCompatible[V, _NativeUnaryRef[A, R, E, F, True, o]]:
    """Traverse with a closure callback using the target family's collector."""
    comptime assert G.CollectError[V, _NativeUnaryRef[A, R, E, F, True, o]] == G.CollectError[V, _ErrorProbe[A, R, E]]
    return _traverse_as[ListFamily, G, V, _NativeUnaryRef[A, R, E, F, True, o], G.CollectError[V, _ErrorProbe[A, R, E]]](_NativeUnaryRef[A, R, E, F, True, o](Pointer(to=function)), source^)

def traverse[R: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R]](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises G.CollectError[V, _ErrorProbe[NoneType, R, Never]] -> G.Collected[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]] where not conforms_to(R, RegisterPassable) and G.CollectCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]:
    """Traverse with a thin callback using the target family's collector."""
    comptime assert G.CollectError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]] == G.CollectError[V, _ErrorProbe[NoneType, R, Never]]
    return _traverse_as[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], G.CollectError[V, _ErrorProbe[NoneType, R, Never]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^)

def traverse[R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R]](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises G.CollectError[V, _ErrorProbe[NoneType, R, Never]] -> G.Collected[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]] where G.CollectCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]:
    """Traverse with a thin callback using the target family's collector."""
    comptime assert G.CollectError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]] == G.CollectError[V, _ErrorProbe[NoneType, R, Never]]
    return _traverse_as[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], G.CollectError[V, _ErrorProbe[NoneType, R, Never]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^)

def traverse[R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, G: Applicative = _InferredApplicative[R]](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) raises E thin -> R) raises G.CollectError[V, _ErrorProbe[NoneType, R, E]] -> G.Collected[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]] where G.CollectCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]:
    """Traverse with a thin callback using the target family's collector."""
    comptime assert G.CollectError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]] == G.CollectError[V, _ErrorProbe[NoneType, R, E]]
    return _traverse_as[ListFamily, G, V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], G.CollectError[V, _ErrorProbe[NoneType, R, E]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True](function), source^)

def par_traverse_void[V: Movable & Deinitable, F: UnaryContract & Movable & Deinitable, //, I: Functor = _NativeFamily[F.Out], X: AnyType = _InferError](var source: V, var function: F) raises _EntryError[X, _ParOf[I]._LoopError[V, F, _Discard[_ParOf[I].Element[F.Out]]]] -> _ParOf[I]._Looped[V, F, _Discard[_ParOf[I].Element[F.Out]]] where conforms_to(I, Parallel) and _Source[V].Element == F.Arg and _CarrierCompatible[_ParOf[I], F.Out] and _ParOf[I]._LoopCompatible[V, F, _Discard[_ParOf[I].Element[F.Out]]]:
    """Run effects concurrently through the family's Par, without retaining successful outputs.

    Parameters:
        V: The consumed source or carrier type.
        F: The callback type, retaining its receiver, captures and error contract.
        I: The explicit capability family, including its result and error semantics.
        X: The exact native error type; traversal can supply it as generic evidence, which is checked without converting errors.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, consumed; calls follow the operation's evaluation order.

    Returns:
        The Parallel family's effect of NoneType, without an output collection. For `Async[E]` the effects run concurrently as child fibers, with `par_traverse`'s failure and cancellation contract.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    return _traverse_void[V, F, _ParOf[I], _EntryError[X, _ParOf[I]._LoopError[V, F, _Discard[_ParOf[I].Element[F.Out]]]]](function^, source^)

def par_traverse_void[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R], F: def(var A) -> R = def(var A) -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, _ParOf[I]._LoopError[V, _NativeUnaryRef[A, R, Never, F, False, o], _Discard[_ParOf[I].Element[_NativeUnaryRef[A, R, Never, F, False, o].Out]]]] -> _ParOf[I]._Looped[V, _NativeUnaryRef[A, R, Never, F, False, o], _Discard[_ParOf[I].Element[_NativeUnaryRef[A, R, Never, F, False, o].Out]]] where conforms_to(I, Parallel) and downcast[_Source[V].Element, Movable & Deinitable] == A and _CarrierCompatible[_ParOf[I], R] and _ParOf[I]._LoopCompatible[V, _NativeUnaryRef[A, R, Never, F, False, o], _Discard[_ParOf[I].Element[_NativeUnaryRef[A, R, Never, F, False, o].Out]]]:
    """Run effects concurrently through the family's Par, without retaining successful outputs."""
    return _traverse_void[V, _NativeUnaryRef[A, R, Never, F, False, o], _ParOf[I], _EntryError[X, _ParOf[I]._LoopError[V, _NativeUnaryRef[A, R, Never, F, False, o], _Discard[_ParOf[I].Element[_NativeUnaryRef[A, R, Never, F, False, o].Out]]]]](_NativeUnaryRef[A, R, Never, F, False, o](Pointer(to=function)), source^)

def par_traverse_void[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R], E: Movable & Deinitable = Never, F: def(var A) raises E -> R = def(var A) raises E -> R, X: AnyType = _InferError](var source: V, ref[o] function: F) raises _EntryError[X, _ParOf[I]._LoopError[V, _ErrorProbe[A, R, E], _Discard[_ParOf[I].Element[_ErrorProbe[A, R, E].Out]]]] -> _ParOf[I]._Looped[V, _NativeUnaryRef[A, R, E, F, True, o], _Discard[_ParOf[I].Element[_NativeUnaryRef[A, R, E, F, True, o].Out]]] where conforms_to(I, Parallel) and downcast[_Source[V].Element, Movable & Deinitable] == A and _CarrierCompatible[_ParOf[I], R] and _ParOf[I]._LoopCompatible[V, _NativeUnaryRef[A, R, E, F, True, o], _Discard[_ParOf[I].Element[_NativeUnaryRef[A, R, E, F, True, o].Out]]]:
    """Run effects concurrently through the family's Par, without retaining successful outputs."""
    comptime assert _EntryError[X, _ParOf[I]._LoopError[V, _NativeUnaryRef[A, R, E, F, True, o], _Discard[_ParOf[I].Element[_NativeUnaryRef[A, R, E, F, True, o].Out]]]] == _EntryError[X, _ParOf[I]._LoopError[V, _ErrorProbe[A, R, E], _Discard[_ParOf[I].Element[_ErrorProbe[A, R, E].Out]]]]
    return _traverse_void[V, _NativeUnaryRef[A, R, E, F, True, o], _ParOf[I], _EntryError[X, _ParOf[I]._LoopError[V, _ErrorProbe[A, R, E], _Discard[_ParOf[I].Element[_ErrorProbe[A, R, E].Out]]]]](_NativeUnaryRef[A, R, E, F, True, o](Pointer(to=function)), source^)

def par_traverse_void[R: Movable & Deinitable, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _EntryError[X, _ParOf[I]._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]] -> _ParOf[I]._Looped[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]] where conforms_to(I, Parallel) and not conforms_to(R, RegisterPassable) and _CarrierCompatible[_ParOf[I], R] and _ParOf[I]._LoopCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]:
    """Run effects concurrently through the family's Par, without retaining successful outputs."""
    return _traverse_void[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _ParOf[I], _EntryError[X, _ParOf[I]._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^)

def par_traverse_void[R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _EntryError[X, _ParOf[I]._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]] -> _ParOf[I]._Looped[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]] where conforms_to(I, Parallel) and True and _CarrierCompatible[_ParOf[I], R] and _ParOf[I]._LoopCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]:
    """Run effects concurrently through the family's Par, without retaining successful outputs."""
    return _traverse_void[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _ParOf[I], _EntryError[X, _ParOf[I]._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False].Out]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^)

def par_traverse_void[R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R], X: AnyType = _InferError](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) raises E thin -> R) raises _EntryError[X, _ParOf[I]._LoopError[V, _ErrorProbe[NoneType, R, E], _Discard[_ParOf[I].Element[_ErrorProbe[NoneType, R, E].Out]]]] -> _ParOf[I]._Looped[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True].Out]]] where conforms_to(I, Parallel) and True and _CarrierCompatible[_ParOf[I], R] and _ParOf[I]._LoopCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True].Out]]]:
    """Run effects concurrently through the family's Par, without retaining successful outputs."""
    comptime assert _EntryError[X, _ParOf[I]._LoopError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _Discard[_ParOf[I].Element[NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True].Out]]]] == _EntryError[X, _ParOf[I]._LoopError[V, _ErrorProbe[NoneType, R, E], _Discard[_ParOf[I].Element[_ErrorProbe[NoneType, R, E].Out]]]]
    return _traverse_void[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _ParOf[I], _EntryError[X, _ParOf[I]._LoopError[V, _ErrorProbe[NoneType, R, E], _Discard[_ParOf[I].Element[_ErrorProbe[NoneType, R, E].Out]]]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True](function), source^)

def par_traverse[F: _UnaryViewable, o: ImmOrigin, V: Movable & Deinitable, //, I: Functor = _ViewFamily[F, o]](var source: V, ref[o] function: F) raises _ParOf[I].CollectError[V, F._View[o]] -> _ParOf[I].Collected[V, F._View[o]] where conforms_to(I, Parallel) and _Source[V].Element == F._View[o].Arg and _ParOf[I].CollectCompatible[V, F._View[o]]:
    """Traverse with a view callback using the target family's collector.

    Parameters:
        F: The callback type, retaining its receiver, captures and error contract.
        o: The origin of the borrowed native callback.
        V: The consumed source or carrier type.
        I: The explicit capability family, including its result and error semantics.

    Args:
        source: The source, consumed with its native origins; iterator sources are not restarted.
        function: The callback, borrowed in place; calls follow the operation's evaluation order.

    Returns:
        A Result containing the transformed source shape (List for Iter), or stored errors accumulated in source order. Every finite input is visited unless a native error is raised.

    Raises:
        The first native error from a callback or the selected family. Stored failures stay in the effect.
    """
    comptime assert _ParOf[I].CollectError[V, F._View[o]] == _ParOf[I].CollectError[V, F._View[o]]
    return _traverse_as[ListFamily, _ParOf[I], V, F._View[o], _ParOf[I].CollectError[V, F._View[o]]](function._unary_view(), source^)

def par_traverse[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R], F: def(var A) -> R = def(var A) -> R](var source: V, ref[o] function: F) raises _ParOf[I].CollectError[V, _ErrorProbe[A, R, Never]] -> _ParOf[I].Collected[V, _NativeUnaryRef[A, R, Never, F, False, o]] where conforms_to(I, Parallel) and downcast[_Source[V].Element, Movable & Deinitable] == A and _ParOf[I].CollectCompatible[V, _NativeUnaryRef[A, R, Never, F, False, o]]:
    """Traverse with a closure callback using the target family's collector."""
    comptime assert _ParOf[I].CollectError[V, _NativeUnaryRef[A, R, Never, F, False, o]] == _ParOf[I].CollectError[V, _ErrorProbe[A, R, Never]]
    return _traverse_as[ListFamily, _ParOf[I], V, _NativeUnaryRef[A, R, Never, F, False, o], _ParOf[I].CollectError[V, _ErrorProbe[A, R, Never]]](_NativeUnaryRef[A, R, Never, F, False, o](Pointer(to=function)), source^)

def par_traverse[A: Movable & Deinitable, R: Movable & Deinitable, o: ImmOrigin, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R], E: Movable & Deinitable = Never, F: def(var A) raises E -> R = def(var A) raises E -> R](var source: V, ref[o] function: F) raises _ParOf[I].CollectError[V, _ErrorProbe[A, R, E]] -> _ParOf[I].Collected[V, _NativeUnaryRef[A, R, E, F, True, o]] where conforms_to(I, Parallel) and downcast[_Source[V].Element, Movable & Deinitable] == A and _ParOf[I].CollectCompatible[V, _NativeUnaryRef[A, R, E, F, True, o]]:
    """Traverse with a closure callback using the target family's collector."""
    comptime assert _ParOf[I].CollectError[V, _NativeUnaryRef[A, R, E, F, True, o]] == _ParOf[I].CollectError[V, _ErrorProbe[A, R, E]]
    return _traverse_as[ListFamily, _ParOf[I], V, _NativeUnaryRef[A, R, E, F, True, o], _ParOf[I].CollectError[V, _ErrorProbe[A, R, E]]](_NativeUnaryRef[A, R, E, F, True, o](Pointer(to=function)), source^)

def par_traverse[R: Movable & Deinitable, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R]](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, Never]] -> _ParOf[I].Collected[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]] where conforms_to(I, Parallel) and not conforms_to(R, RegisterPassable) and _ParOf[I].CollectCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]:
    """Traverse with a thin callback using the target family's collector."""
    comptime assert _ParOf[I].CollectError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]] == _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, Never]]
    return _traverse_as[ListFamily, _ParOf[I], V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, Never]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^)

def par_traverse[R: RegisterPassable & Deinitable, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R]](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) thin -> R) raises _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, Never]] -> _ParOf[I].Collected[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]] where conforms_to(I, Parallel) and _ParOf[I].CollectCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]]:
    """Traverse with a thin callback using the target family's collector."""
    comptime assert _ParOf[I].CollectError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False]] == _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, Never]]
    return _traverse_as[ListFamily, _ParOf[I], V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False], _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, Never]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, Never, type_of(function), False](function), source^)

def par_traverse[R: Movable & Deinitable, E: Movable & Deinitable, V: Movable & Deinitable, //, I: Functor = _NativeFamily[R]](var source: V, function: def(var _NativeOwnedArg[downcast[_Source[V].Element, Movable & Deinitable]]) raises E thin -> R) raises _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, E]] -> _ParOf[I].Collected[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]] where conforms_to(I, Parallel) and _ParOf[I].CollectCompatible[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]]:
    """Traverse with a thin callback using the target family's collector."""
    comptime assert _ParOf[I].CollectError[V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True]] == _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, E]]
    return _traverse_as[ListFamily, _ParOf[I], V, NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True], _ParOf[I].CollectError[V, _ErrorProbe[NoneType, R, E]]](NativeUnary[downcast[_Source[V].Element, Movable & Deinitable], R, E, type_of(function), True](function), source^)
# --- end traversal conveniences ---
