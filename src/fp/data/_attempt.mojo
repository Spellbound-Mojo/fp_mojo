"""One-shot capture of a library thunk's outcome; Capture owns the public entry points.

`Capture.run(thunk)` and every bound native call delegate here: the thunk is
consumed, called once through `call_once`, and its declared error is stored in
`Err`. Argument bundles and Result storage have separate owners.
"""
from ._result import Result, Ok, Err
from fp.callables._binding import _NativeArguments, _BoundThunk
from fp.callables.protocols import ThunkContract
from fp.callables.invoke import call_once, _OnceThunkAvailable


def _attempt_once[F: ThunkContract & Movable & Deinitable](var function: F) -> Result[F.Out, F.Error]:
    """Consume a library thunk, invoke it once and capture its outcome.

    `call_once` selects its consuming receiver, then mutable, then shared.
    Receiver state, results and errors may be move-only; owned state is
    destroyed on every path. Pass `mut_ref(thunk)` to retain the original
    state for reuse or inspection, including after a captured failure.
    References in the result or error must belong to owners that outlive the
    consumed thunk.

    Parameters:
        F: A ThunkContract with a shared, mutable or consuming receiver.

    Args:
        function: The thunk, consumed.

    Returns:
        `Ok(result)`, or `Err(error)` for its declared error.
    """
    comptime assert _OnceThunkAvailable[F], "Capture.run: thunk implements no receiver mode"
    try:
        return Result[F.Out, F.Error](Ok(call_once(function^)))
    except error:
        return Result[F.Out, F.Error](Err(error^))


def _attempt_bound[
    R: Movable & Deinitable, X: Movable & Deinitable, raising: Bool,
    B: _NativeArguments, F: Movable & Deinitable, q: ImmOrigin,
](var arguments: B.Values, ref[q] function: F) -> Result[R, X]:
    # Only admission needs the native signature. Borrow the callback in
    # place and let the consuming bundle handle partially moved arguments.
    return _attempt_once(_BoundThunk[B, R, X, F, q, raising](arguments^, Pointer(to=function)))
