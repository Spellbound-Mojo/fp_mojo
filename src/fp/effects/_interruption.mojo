"""The interruption handle an interruptible function receives.

It lives below both families: the async blocking pool and SyncIO's inline
provider build it from a cancellation token, so the request it reports is the
token's, and it stays visible once made.
"""
from fp.callables.protocols import BorrowCallContract, OnceThunk
from fp.callables._receiver import _borrow_once_as
from std.os import abort
from fp._internal.time import Duration
from ._io_core import CancellationToken, _park_interruptibly
from std.ffi import c_int
from fp._internal.os import OSError
from ._async.polling import _Poller, READ_INTEREST, WRITE_INTEREST


struct Interruption:
    """A cancellation request visible to an interruptible function.

    `IO.interruptible` and `SyncIO`'s inline `interruptible` lend it to the
    function for the duration of the call. It is neither copyable nor movable,
    and the function receives it borrowed, so it cannot outlive the call.

    A request stays visible once made, so a function that checks repeatedly
    sees every later check report it; there is no separate
    `interruptibleMany`. Waits made through the handle wake at once when the
    request arrives, on a blocking-pool worker and inline in SyncIO alike. No POSIX signal is sent: a
    function blocked in an operating-system call that does not go through this
    handle is not woken, and cancellation waits for it to return.
    """
    var _token: CancellationToken
    # The worker's poller, which the request interrupts; None inline in SyncIO.
    var _poller: Optional[Pointer[_Poller, MutUntrackedOrigin]]

    def __init__(out self, *, _token: CancellationToken, _poller: Optional[Pointer[_Poller, MutUntrackedOrigin]] = None):
        self._token = _token.copy()
        self._poller = _poller

    def requested(self) -> Bool:
        """Whether cancellation of the interruptible call was requested.

        Safe from the function's thread while another thread requests it: the
        request is an atomic flag, and writes made before the request are
        visible once this returns True.

        Returns:
            True once the call's cancellation was requested; it stays True.
        """
        return self._token.requested()

    def sleep(self, duration: Duration) -> Bool:
        """Wait for a duration, waking early when cancellation is requested.

        On a blocking-pool worker the wait parks in the worker's poller, which
        the request interrupts. Inline in SyncIO it parks in a poller of its
        own, which the cancellation token interrupts.

        Args:
            duration: How long to wait, measured from the call.

        Returns:
            True when the duration elapsed, False when cancellation was
            requested first.
        """
        try:
            return self._wait(None, 0, Optional(duration.copy()))
        except:
            abort("fp.effects: Interruption.sleep could not poll")

    def await_readable(self, fd: RawFileDescriptor, timeout: Optional[Duration] = None) raises OSError -> Bool:
        """Wait until a descriptor is readable, waking early when cancellation is requested.

        The caller owns the descriptor and keeps it open during the wait. Hang-up
        and error conditions count as ready: the caller finds them by reading.

        Args:
            fd: The descriptor.
            timeout: How long to wait at most; None waits until ready or interrupted.

        Returns:
            True when the descriptor is ready; False when cancellation was
            requested or the timeout expired, told apart with `requested()`.

        Raises:
            OSError: From poll.
        """
        return self._wait(Optional(c_int(fd._raw())), READ_INTEREST, timeout)

    def await_writable(self, fd: RawFileDescriptor, timeout: Optional[Duration] = None) raises OSError -> Bool:
        """Wait until a descriptor is writable, waking early when cancellation is requested.

        The caller owns the descriptor and keeps it open during the wait. Hang-up
        and error conditions count as ready: the caller finds them by writing.

        Args:
            fd: The descriptor.
            timeout: How long to wait at most; None waits until ready or interrupted.

        Returns:
            True when the descriptor is ready; False when cancellation was
            requested or the timeout expired, told apart with `requested()`.

        Raises:
            OSError: From poll.
        """
        return self._wait(Optional(c_int(fd._raw())), WRITE_INTEREST, timeout)

    def _wait(self, fd: Optional[c_int], interest: Int16, timeout: Optional[Duration]) raises OSError -> Bool:
        """Every wait goes through the one interruptible park (`_park_interruptibly`)."""
        return _park_interruptibly(self._token, self._poller, fd, interest, timeout)


@fieldwise_init
struct _LendInterruption[F: BorrowCallContract & Movable & Deinitable](OnceThunk):
    """Call an interruptible function with a handle that lives only for the call."""
    var function: Self.F
    var token: CancellationToken
    var poller: Optional[Pointer[_Poller, MutUntrackedOrigin]]
    comptime Out = Self.F.Result
    comptime Error = Self.F.Failure

    def call_once(deinit self) raises Self.Error -> Self.Out:
        comptime assert Self.F.Payload == Interruption
        var handle = Interruption(_token=self.token, _poller=self.poller)
        return _borrow_once_as[Self.Error](rebind[Self.F.Payload](handle), self.function^)
