"""Async and effectful runtime capability traits (Defer, Raise, Cancel, Spawn, Concurrent, Timing, Temporal, Blocking, EvalOn)."""
from fp.algebra.protocols import Monad
from fp.callables.protocols import BorrowCallContract, UnaryContract, ThunkContract
from fp._internal.time import Duration


trait Defer:
    """Build effects that run nothing until the program reaches them.

    A selected family's dictionary: generic code asks for this capability
    instead of naming a concrete family. Providers forward to their existing
    constructors. `delay` runs its function when reached and produces its
    value; `defer` builds the effect to run when reached.
    """
    comptime Family: Monad
    """The family whose carriers this capability builds."""
    comptime DelayCompatible[F: ThunkContract & Movable & Deinitable]: Bool
    """Whether F is admitted: owned, with an error the family accepts."""
    comptime Delayed[F: ThunkContract & Movable & Deinitable]: Movable & Deinitable
    """The carrier running F when reached."""
    comptime DeferCompatible[F: ThunkContract & Movable & Deinitable]: Bool
    """Whether F is admitted and returns one of the family's carriers."""
    comptime Deferred[F: ThunkContract & Movable & Deinitable]: Movable & Deinitable
    """The carrier running the effect F builds when reached."""

    @staticmethod
    def delay[F: ThunkContract & Movable & Deinitable](var function: F) -> Self.Delayed[F]:
        """Run a function when the program reaches it.

        Parameters:
            F: An admitted once-callable thunk.

        Args:
            function: The function, consumed.

        Returns:
            A carrier producing the function's value, or failing with its error.
        """
        ...

    @staticmethod
    def defer[F: ThunkContract & Movable & Deinitable](var factory: F) -> Self.Deferred[F]:
        """Build an effect when the program reaches it.

        Parameters:
            F: An admitted once-callable thunk returning a family carrier.

        Args:
            factory: The factory, consumed.

        Returns:
            A carrier running the effect the factory builds.
        """
        ...


trait Raise:
    """Fail with one ordinary domain error.

    Raising never marks the failure canceled, so the family's recovery handles
    it: raising `e` and recovering with `h` runs `h` on a failure holding only
    `e`. Families whose stored failure cannot carry cancellation can be
    `ApplicativeError` instead.
    """
    comptime Family: Monad
    """The family whose carriers this capability builds."""
    comptime Error: Movable & Deinitable
    """The domain error type."""
    comptime Raised[A: Movable & Deinitable]: Movable & Deinitable
    """The failing carrier for success type A."""

    @staticmethod
    def raise_error[A: Movable & Deinitable](var error: Self.Error) -> Self.Raised[A]:
        """Fail with one error.

        Parameters:
            A: The success type the carrier declares.

        Args:
            error: The error, consumed.

        Returns:
            A carrier failing with an uncanceled failure holding the error.
        """
        ...


trait Cancel:
    """Cancellation, masking and finalization, as Cats Effect's MonadCancel.

    Finalizers run masked with the exact exit, innermost first; a masked region
    defers observing cancellation until it ends or restores the outer state
    through its poll. Providers forward to their existing owners.
    """
    comptime Family: Monad
    """The family whose carriers this capability builds."""
    comptime Error: Movable & Deinitable
    """The domain error type."""
    comptime RegionPoll: Movable & Deinitable
    """The Poll a masked region receives to restore the outer state."""
    comptime Canceled: Movable & Deinitable
    """The unit carrier requesting cancellation of the running program."""
    comptime GuaranteeCompatible[V: Movable & Deinitable, Q: Movable & Deinitable]: Bool
    """Whether V is a family carrier and Q a unit carrier of the same error."""
    comptime Guaranteed[V: Movable & Deinitable, Q: Movable & Deinitable]: Movable & Deinitable
    """The carrier running V, then Q on every exit."""
    comptime OnCanceled[V: Movable & Deinitable, Q: Movable & Deinitable]: Movable & Deinitable
    """The carrier running V, then Q if it was canceled."""
    comptime CaseCompatible[V: Movable & Deinitable, F: Movable & Deinitable]: Bool
    """Whether F builds the finalizer from the exact exit of carrier V."""
    comptime CaseGuaranteed[V: Movable & Deinitable, F: Movable & Deinitable]: Movable & Deinitable
    """The carrier running V, then the finalizer F builds from its exit."""
    comptime UncancelableCompatible[F: UnaryContract & Movable & Deinitable]: Bool
    """Whether F takes RegionPoll and returns a family carrier."""
    comptime Uncanceled[F: UnaryContract & Movable & Deinitable]: Movable & Deinitable
    """The carrier running the region F builds, masked."""
    comptime RestoreCompatible[V: Movable & Deinitable]: Bool
    """Whether V is a family carrier a region's poll can restore."""
    comptime Restored[V: Movable & Deinitable]: Movable & Deinitable
    """The carrier running V with the cancellation state outside a region."""

    @staticmethod
    def canceled() -> Self.Canceled:
        """Request cancellation of the running program.

        Returns:
            A unit carrier; a mask defers observing the request.
        """
        ...

    @staticmethod
    def guarantee[V: Movable & Deinitable, Q: Movable & Deinitable](var program: V, var finalizer: Q) -> Self.Guaranteed[V, Q]:
        """Run a finalizer, masked, after the program on every exit.

        Parameters:
            V: The program's carrier type.
            Q: The finalizer's unit carrier type.

        Args:
            program: The program, consumed.
            finalizer: The finalizer, consumed.

        Returns:
            A carrier with the program's value; finalizer errors follow its errors.
        """
        ...

    @staticmethod
    def on_cancel[V: Movable & Deinitable, Q: Movable & Deinitable](var program: V, var finalizer: Q) -> Self.OnCanceled[V, Q]:
        """Run a finalizer, masked, only if the program is canceled.

        Parameters:
            V: The program's carrier type.
            Q: The finalizer's unit carrier type.

        Args:
            program: The program, consumed.
            finalizer: The finalizer, consumed.

        Returns:
            A carrier with the program's outcome and any finalizer errors.
        """
        ...

    @staticmethod
    def guarantee_case[V: Movable & Deinitable, F: Movable & Deinitable](var program: V, var finalizer: F) -> Self.CaseGuaranteed[V, F]:
        """Run a finalizer built from the program's exact exit, masked.

        Parameters:
            V: The program's carrier type.
            F: The provider's finalizer type, built from the exit.

        Args:
            program: The program, consumed.
            finalizer: The finalizer, consumed.

        Returns:
            A carrier with the program's value; finalizer errors follow its errors.
        """
        ...

    @staticmethod
    def restore[V: Movable & Deinitable](poll: Self.RegionPoll, var program: V) -> Self.Restored[V]:
        """Run part of a masked region with the cancellation state outside it.

        Parameters:
            V: The program's carrier type.

        Args:
            poll: The region's poll, borrowed.
            program: The program, consumed.

        Returns:
            A carrier observing cancellation as the code outside the region does.
        """
        ...

    @staticmethod
    def uncancelable[F: UnaryContract & Movable & Deinitable](var body: F) -> Self.Uncanceled[F]:
        """Run a region masked; its poll restores the outer cancellation state.

        Parameters:
            F: A once-callable taking RegionPoll and returning a family carrier.

        Args:
            body: The region's factory, consumed.

        Returns:
            The region's carrier, masked.
        """
        ...


trait Spawn(Cancel):
    """Fibers, as Cats Effect's GenSpawn, without public fiber identity.

    A started fiber runs beside the fiber that started it, its owner, which
    drains it before completing. Joining takes its outcome once.
    """
    comptime Handle[T: Movable & Deinitable]: Movable & Deinitable
    """The handle of a started fiber with success type T."""
    comptime StartCompatible[V: Movable & Deinitable]: Bool
    """Whether V is a family carrier that can be started."""
    comptime Started[V: Movable & Deinitable]: Movable & Deinitable
    """The carrier producing the handle of V started as a fiber."""
    comptime Joined[T: Movable & Deinitable]: Movable & Deinitable
    """The carrier producing a fiber's outcome with success type T."""
    comptime Stopped: Movable & Deinitable
    """The unit carrier that cancels a fiber and waits for it."""
    comptime Forever[A: Movable & Deinitable]: Movable & Deinitable
    """The carrier that waits until canceled, with success type A."""
    comptime Ceded: Movable & Deinitable
    """The unit carrier that yields to other work once."""
    comptime Backgrounded[V: Movable & Deinitable]: Movable & Deinitable
    """The resource that runs V as a fiber while it is in use."""

    @staticmethod
    def start[V: Movable & Deinitable](var program: V) -> Self.Started[V]:
        """Start the program as a fiber owned by the running fiber.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.

        Returns:
            A carrier producing the fiber's handle.
        """
        ...

    @staticmethod
    def join[T: Movable & Deinitable](var fiber: Self.Handle[T]) -> Self.Joined[T]:
        """Wait for a fiber and its cleanup, then take its outcome.

        Parameters:
            T: The fiber's success type.

        Args:
            fiber: The handle, consumed.

        Returns:
            A carrier producing the fiber's outcome.
        """
        ...

    @staticmethod
    def cancel[T: Movable & Deinitable](fiber: Self.Handle[T]) -> Self.Stopped:
        """Cancel a fiber and wait for it to finish, without its outcome.

        Parameters:
            T: The fiber's success type.

        Args:
            fiber: The handle, borrowed.

        Returns:
            A unit carrier completing after the fiber terminates.
        """
        ...

    @staticmethod
    def never[A: Movable & Deinitable]() -> Self.Forever[A]:
        """Wait until canceled.

        Parameters:
            A: The success type the carrier declares.

        Returns:
            A carrier that never produces a value.
        """
        ...

    @staticmethod
    def cede() -> Self.Ceded:
        """Yield to other runnable work once.

        Returns:
            A unit carrier that is runnable again after one yield.
        """
        ...

    @staticmethod
    def background[V: Movable & Deinitable](var program: V) -> Self.Backgrounded[V]:
        """Run the program as a fiber while a resource is in use, as Cats Effect's `background`.

        Acquiring the resource starts the fiber; releasing it cancels the
        fiber and waits for it. The resource's value joins the fiber.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.

        Returns:
            The resource.
        """
        ...


trait EvalOn(Spawn):
    """Run programs on another execution context, as Cats Effect's Async.evalOn family.

    A program evaluated on a context runs there, as its own root, and the
    caller resumes on its own context with the program's outcome. Success,
    failure and cancellation pass through unchanged; canceling the caller
    cancels the program and waits for it. Async's contexts are
    `ExecutionContext` values: a `Runtime` or a `BlockingPool`.
    """
    comptime Context: Copyable & Deinitable
    """Where a program can be evaluated."""
    comptime EvalOnCompatible[V: Movable & Deinitable]: Bool
    """Whether V is a family carrier; a value or error tied to its root is rejected where the family checks it."""
    comptime EvaluatedOn[V: Movable & Deinitable]: Movable & Deinitable
    """The carrier running V on a context."""
    comptime StartedOn[V: Movable & Deinitable]: Movable & Deinitable
    """The carrier producing the handle of V started as a fiber that runs on a context."""
    comptime BackgroundedOn[V: Movable & Deinitable]: Movable & Deinitable
    """The resource that runs V on a context as a fiber while it is in use."""
    comptime CurrentContext: Movable & Deinitable
    """The carrier producing the running program's context, if it has one."""

    @staticmethod
    def eval_on[V: Movable & Deinitable](var program: V, target: Self.Context) -> Self.EvaluatedOn[V]:
        """Run the program on `target`, then resume on the caller's context.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.
            target: The context to run on.

        Returns:
            A carrier with the program's outcome.
        """
        ...

    @staticmethod
    def start_on[V: Movable & Deinitable](var program: V, target: Self.Context) -> Self.StartedOn[V]:
        """Start the program as a fiber of the running fiber whose work runs on `target`.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.
            target: The context to run on.

        Returns:
            A carrier producing the fiber's handle.
        """
        ...

    @staticmethod
    def background_on[V: Movable & Deinitable](var program: V, target: Self.Context) -> Self.BackgroundedOn[V]:
        """Run the program on `target` as a fiber while a resource is in use, as Cats Effect's `backgroundOn`.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.
            target: The context to run on.

        Returns:
            The resource.
        """
        ...

    @staticmethod
    def execution_context() -> Self.CurrentContext:
        """The context running the current program, if it has one.

        Returns:
            A carrier producing the context, or none.
        """
        ...


trait Concurrent(Spawn):
    """Shared cells and single-assignment values, as Cats Effect's GenConcurrent.

    A provider names its handle types; copies of a handle share its state.
    Creating one is an effect, so each run of a program creates fresh state.
    Updates are atomic with respect to other fibers and never suspend; reading
    a deferred value waits until it is completed.
    """
    comptime RefHandle[T: Movable & Deinitable]: Copyable & Deinitable
    """A shared cell holding T."""
    comptime DeferredHandle[T: Copyable & Deinitable]: Copyable & Deinitable
    """A single-assignment value of T whose readers receive copies."""
    comptime RefMade[T: Movable & Deinitable]: Movable & Deinitable
    """The carrier producing a new RefHandle[T]."""
    comptime DeferredMade[T: Copyable & Deinitable]: Movable & Deinitable
    """The carrier producing a new, empty DeferredHandle[T]."""
    comptime RefRead[T: Copyable & Deinitable]: Movable & Deinitable
    """The carrier producing a copy of a cell's state."""
    comptime RefWritten: Movable & Deinitable
    """The unit carrier that replaces a cell's state."""
    comptime UpdateCompatible[T: Movable & Deinitable, F: UnaryContract & Movable & Deinitable]: Bool
    """Whether F is an admitted non-raising transformation from T to T."""
    comptime RefUpdated[T: Movable & Deinitable, F: UnaryContract & Movable & Deinitable]: Movable & Deinitable
    """The unit carrier that transforms a cell's state with F."""
    comptime ModifyCompatible[T: Movable & Deinitable, A: Movable & Deinitable, F: UnaryContract & Movable & Deinitable]: Bool
    """Whether F is an admitted non-raising transformation from T to (T, A)."""
    comptime RefModified[T: Movable & Deinitable, A: Movable & Deinitable, F: UnaryContract & Movable & Deinitable]: Movable & Deinitable
    """The carrier that replaces a cell's state with F and produces A."""
    comptime DeferredCompleted: Movable & Deinitable
    """The carrier producing whether a completion won."""
    comptime DeferredRead[T: Copyable & Deinitable]: Movable & Deinitable
    """The carrier waiting for a deferred value and producing a copy."""

    @staticmethod
    def make_ref[T: Movable & Deinitable](var value: T) -> Self.RefMade[T]:
        """Create a shared cell when the program reaches it.

        Parameters:
            T: The state type.

        Args:
            value: The initial state, consumed.

        Returns:
            A carrier producing the new cell.
        """
        ...

    @staticmethod
    def make_deferred[T: Copyable & Deinitable]() -> Self.DeferredMade[T]:
        """Create an empty deferred value when the program reaches it.

        Parameters:
            T: The value type.

        Returns:
            A carrier producing the new deferred value.
        """
        ...

    @staticmethod
    def get_ref[T: Copyable & Deinitable](cell: Self.RefHandle[T]) -> Self.RefRead[T]:
        """Copy a cell's state.

        Parameters:
            T: The state type.

        Args:
            cell: The cell, borrowed.

        Returns:
            A carrier producing the copy.
        """
        ...

    @staticmethod
    def set_ref[T: Movable & Deinitable](cell: Self.RefHandle[T], var value: T) -> Self.RefWritten:
        """Replace a cell's state.

        Parameters:
            T: The state type.

        Args:
            cell: The cell, borrowed.
            value: The replacement, consumed.

        Returns:
            A unit carrier.
        """
        ...

    @staticmethod
    def update_ref[T: Movable & Deinitable, F: UnaryContract & Movable & Deinitable](cell: Self.RefHandle[T], var function: F) -> Self.RefUpdated[T, F]:
        """Transform a cell's state atomically.

        Parameters:
            T: The state type.
            F: A non-raising transformation from T to T.

        Args:
            cell: The cell, borrowed.
            function: The transformation, consumed.

        Returns:
            A unit carrier.
        """
        ...

    @staticmethod
    def modify_ref[T: Movable & Deinitable, A: Movable & Deinitable, F: UnaryContract & Movable & Deinitable](cell: Self.RefHandle[T], var function: F) -> Self.RefModified[T, A, F]:
        """Consume and replace a cell's state atomically, producing a result.

        Parameters:
            T: The state type.
            A: The result type.
            F: A non-raising transformation from T to (T, A).

        Args:
            cell: The cell, borrowed.
            function: The transformation, consumed.

        Returns:
            A carrier producing A.
        """
        ...

    @staticmethod
    def complete_deferred[T: Copyable & Deinitable](deferred: Self.DeferredHandle[T], var value: T) -> Self.DeferredCompleted:
        """Assign a deferred value once.

        Parameters:
            T: The value type.

        Args:
            deferred: The deferred value, borrowed.
            value: The value, consumed.

        Returns:
            A carrier producing whether this completion won; later ones change nothing.
        """
        ...

    @staticmethod
    def get_deferred[T: Copyable & Deinitable](deferred: Self.DeferredHandle[T]) -> Self.DeferredRead[T]:
        """Wait for a deferred value, unless canceled.

        Parameters:
            T: The value type.

        Args:
            deferred: The deferred value, borrowed.

        Returns:
            A carrier producing a copy of the value.
        """
        ...


trait Timing:
    """Read monotonic and wall-clock time, as Cats Effect's Clock.

    Readings come from the clock the running program inherits: the system
    clocks, or a manual clock that moves only when its owner advances it.
    Instant values compare only within that clock. A SystemTime is a separate
    wall-clock timestamp, never an Instant: the system wall clock can be set
    backward, so elapsed time belongs to `monotonic`. A manual clock's wall
    time is the Unix epoch plus its monotonic reading, as in Cats Effect's
    TestControl.
    """
    comptime Family: Monad
    """The family whose carriers this capability builds."""
    comptime Monotonic: Movable & Deinitable
    """The carrier producing the current Instant."""
    comptime RealTime: Movable & Deinitable
    """The carrier producing the current SystemTime."""
    comptime TimedCompatible[V: Movable & Deinitable]: Bool
    """Whether V is a family carrier that can be timed."""
    comptime Timed[V: Movable & Deinitable]: Movable & Deinitable
    """The carrier producing the elapsed Duration with V's value."""

    @staticmethod
    def monotonic() -> Self.Monotonic:
        """Read the inherited clock when the program reaches it.

        Returns:
            A carrier producing the current Instant.
        """
        ...

    @staticmethod
    def real_time() -> Self.RealTime:
        """Read the inherited wall clock when the program reaches it, as Cats Effect's Clock.realTime.

        Returns:
            A carrier producing the current SystemTime.
        """
        ...

    @staticmethod
    def timed[V: Movable & Deinitable](var program: V) -> Self.Timed[V]:
        """Run a program and measure it on the inherited clock.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.

        Returns:
            A carrier producing (elapsed Duration, value); a failure has no duration.
        """
        ...


trait Temporal(Concurrent, Timing):
    """Sleeping and timeouts, as Cats Effect's GenTemporal.

    Durations are measured on the inherited clock. A sleep suspends on a
    timer rather than polling, and a manual clock completes it only when
    advanced. A timeout cancels the program and waits for it to finish before
    the fallback runs.
    """
    comptime Slept: Movable & Deinitable
    """The unit carrier that waits for a duration."""
    comptime TemporalCompatible[V: Movable & Deinitable]: Bool
    """Whether V is a family carrier that sleeps and timeouts can run."""
    comptime TimedOut[V: Movable & Deinitable]: Movable & Deinitable
    """The carrier running V with a deadline."""
    comptime DelayedBy[V: Movable & Deinitable]: Movable & Deinitable
    """The carrier running V after a sleep."""
    comptime Waited[V: Movable & Deinitable]: Movable & Deinitable
    """The carrier running V, then sleeping, with V's value."""

    @staticmethod
    def sleep(duration: Duration) -> Self.Slept:
        """Wait for a duration measured from when the program reaches it.

        Args:
            duration: Non-negative time to wait before resuming.

        Returns:
            A unit carrier.
        """
        ...

    @staticmethod
    def timeout_to[V: Movable & Deinitable](var program: V, duration: Duration, var fallback: V) -> Self.TimedOut[V]:
        """Fall back after a duration, preferring the program's drained result.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.
            duration: The deadline, measured from entry.
            fallback: Runs if the deadline passes first, consumed.

        Returns:
            A carrier with the program's or the fallback's outcome.
        """
        ...

    @staticmethod
    def timeout_after[V: Movable & Deinitable](var program: V, duration: Duration, var fallback: V) -> Self.TimedOut[V]:
        """Fall back after a duration by first terminal outcome.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.
            duration: The deadline, measured from entry.
            fallback: Runs if the deadline passes first, consumed.

        Returns:
            A carrier with the program's or the fallback's outcome.
        """
        ...

    @staticmethod
    def timeout[V: Movable & Deinitable](var program: V, duration: Duration, var error: Self.Error) -> Self.TimedOut[V]:
        """Fail with an error after a duration, preferring the program's drained result.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.
            duration: The deadline, measured from entry.
            error: The domain error raised on timeout, consumed.

        Returns:
            A carrier with the program's outcome or the error.
        """
        ...

    @staticmethod
    def delay_by[V: Movable & Deinitable](var program: V, duration: Duration) -> Self.DelayedBy[V]:
        """Sleep, then run the program.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.
            duration: The sleep before it.

        Returns:
            A carrier with the program's outcome.
        """
        ...

    @staticmethod
    def and_wait[V: Movable & Deinitable](var program: V, duration: Duration) -> Self.Waited[V]:
        """Run the program, then sleep, keeping its value.

        Parameters:
            V: The program's carrier type.

        Args:
            program: The program, consumed.
            duration: The sleep after it.

        Returns:
            A carrier with the program's value after the sleep.
        """
        ...


trait Blocking:
    """Run blocking functions without blocking other work, as Cats Effect's blocking and interruptible.

    Async runs each function on a worker of the root's blocking pool while
    other fibers keep running; SyncIO runs it inline, on the calling thread,
    which the synchronous family blocks anyway. `blocking` cannot be canceled:
    cancellation and timeouts wait for it. `interruptible` lends the function
    an Interruption handle that reports a cancellation request, and
    cancellation completes when the function returns. Functions follow the
    family's callback rule: owned callables and plain functions, never
    closures or borrowed views. In Async the function, its result and its
    error move to another thread, which the caller asserts is safe.
    """
    comptime Family: Monad
    """The family whose carriers this capability builds."""
    comptime BlockingCompatible[F: ThunkContract & Movable & Deinitable]: Bool
    """Whether F is admitted: owned, with an error the family accepts."""
    comptime Blocked[F: ThunkContract & Movable & Deinitable]: Movable & Deinitable
    """The carrier running F as a blocking call."""
    comptime InterruptibleCompatible[F: BorrowCallContract & Movable & Deinitable]: Bool
    """Whether F is admitted: owned, borrowing an Interruption, with an error the family accepts."""
    comptime Interrupted[F: BorrowCallContract & Movable & Deinitable]: Movable & Deinitable
    """The carrier running F as an interruptible call."""

    @staticmethod
    def blocking[F: ThunkContract & Movable & Deinitable](var function: F) -> Self.Blocked[F]:
        """Run a blocking function when the program reaches it.

        Parameters:
            F: An admitted once-callable thunk.

        Args:
            function: The function, consumed.

        Returns:
            A carrier producing the function's value, or failing with its error.
        """
        ...

    @staticmethod
    def interruptible[F: BorrowCallContract & Movable & Deinitable](var function: F) -> Self.Interrupted[F]:
        """Run a blocking function that observes cancellation through an Interruption.

        Parameters:
            F: An admitted once-callable borrowing an Interruption.

        Args:
            function: The function, consumed.

        Returns:
            A carrier producing the function's value; canceled after it returns
            when cancellation was requested.
        """
        ...


