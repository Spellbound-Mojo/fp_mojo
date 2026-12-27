"""One borrowed submission and one masked completion attempt on a host thread."""

from std.memory import ImmPointer, ArcPointer
from fp.effects import CancellationToken, Outcome, delay, lift_resource, resource, run_io
from fp.callables import OnceThunk, OnceUnary


trait Submission:
    """The caller owns all storage, including after an inconclusive wait.

    Validation must not enqueue. Submit may enqueue any prefix before
    raising. Completion must handle an empty queue. Do not reuse or drop
    storage on a wait failure until the owner separately proves quiescence.
    """
    comptime Failure: Movable & Deinitable

    def validate(self) raises Self.Failure:
        ...

    def submit(self) raises Self.Failure:
        ...

    def complete(self) raises Self.Failure:
        ...


enum SubmissionState:
    """Knowledge about this submission, independent of its typed outcome."""
    case unsubmitted
    case unconfirmed
    case completed


@fieldwise_init
struct SubmissionReport[E: Movable & Deinitable](Movable):
    var state: SubmissionState
    var outcome: Outcome[NoneType, Self.E]

    def quiescent(self) -> Bool:
        """Whether this scope has ruled out outstanding work of its own."""
        return self.state != .unconfirmed

    def into_outcome(deinit self) -> Outcome[NoneType, Self.E]:
        return self.outcome^


@fieldwise_init
struct _Validate[T: Submission, o: ImmOrigin](OnceThunk):
    var job: ImmPointer[Self.T, Self.o]
    var state: ArcPointer[SubmissionState]
    comptime Out = Tuple[ImmPointer[Self.T, Self.o], ArcPointer[SubmissionState]]
    comptime Error = Self.T.Failure

    def call_once(deinit self) raises Self.Error -> Self.Out:
        self.job[].validate()
        # This cell belongs to one synchronous host run. Its shared owner
        # crosses acquisition and release without mutable-origin aliasing.
        # Even a failed first submit may have queued work.
        self.state[] = .unconfirmed
        return (self.job, self.state^)


@fieldwise_init
struct _Enqueue[T: Submission, o: ImmOrigin](OnceThunk):
    var job: ImmPointer[Self.T, Self.o]
    comptime Out = NoneType
    comptime Error = Self.T.Failure

    def call_once(deinit self) raises Self.Error -> NoneType:
        self.job[].submit()
        return None


@fieldwise_init
struct _Complete[T: Submission, o: ImmOrigin](OnceUnary):
    comptime Arg = _Validate[Self.T, Self.o].Out
    comptime Out = NoneType
    comptime Error = Self.T.Failure

    def call_once(deinit self, var lease: Self.Arg) raises Self.Error -> NoneType:
        lease[0][].complete()
        lease[1][] = .completed
        return None


def submit_and_wait[T: Submission](
    ref job: T, token: CancellationToken,
) -> SubmissionReport[T.Failure]:
    """Retain the caller's owners until a successful wait or independent proof."""
    var state = ArcPointer(SubmissionState.unsubmitted)
    var borrow = ImmPointer(to=job)
    comptime Release = _Complete[T, origin_of(job)]
    var lease = resource[T.Failure](_Validate(borrow, state.copy()), Release())
    var enqueue = delay[T.Failure](_Enqueue(borrow))
    var outcome = run_io(lift_resource(lease^).surround(enqueue^), token)
    return SubmissionReport[T.Failure](state[], outcome^)
