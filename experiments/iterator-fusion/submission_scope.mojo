"""One borrowed submission and one masked completion attempt on a host thread."""

from std.memory import ImmPointer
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


@fieldwise_init
struct _Validate[T: Submission, o: ImmOrigin](OnceThunk):
    var job: ImmPointer[Self.T, Self.o]
    comptime Out = ImmPointer[Self.T, Self.o]
    comptime Error = Self.T.Failure

    def call_once(deinit self) raises Self.Error -> Self.Out:
        self.job[].validate()
        return self.job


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
    comptime Arg = ImmPointer[Self.T, Self.o]
    comptime Out = NoneType
    comptime Error = Self.T.Failure

    def call_once(deinit self, var job: Self.Arg) raises Self.Error -> NoneType:
        job[].complete()
        return None


def submit_and_wait[T: Submission](ref job: T, token: CancellationToken) -> Outcome[NoneType, T.Failure]:
    """Wait explicitly outside Graph. The protected scope borrows the caller's owners."""
    var borrow = ImmPointer(to=job)
    var lease = resource[T.Failure](_Validate(borrow), _Complete[T, origin_of(job)]())
    var enqueue = delay[T.Failure](_Enqueue(borrow))
    return run_io(lift_resource(lease^).surround(enqueue^), token)
