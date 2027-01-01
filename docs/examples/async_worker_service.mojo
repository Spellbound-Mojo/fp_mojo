"""End-to-end async worker service: Resource, Queue, Semaphore, Supervisor, par_traverse_n, and TestControl."""
from std.testing import assert_equal, assert_true
from fp.algebra import par_traverse_n
from fp.callables import BorrowOnceCallable, OnceUnary, Unary
from fp.effects import Outcome
from fp.effects.async_runtime import (
    Deferred,
    Duration,
    Fiber,
    IO,
    Queue,
    Ref,
    Resource,
    Semaphore,
    Supervisor,
    TestControl,
)


def unwrap[T: Movable & Deinitable](var outcome: Outcome[T, String]) -> T:
    var ok = outcome.take().to_optional()
    return ok.take()


def bump(var n: Int) -> Int:
    return n + 1


def mark_true(var prev: Bool) -> Bool:
    return True


@fieldwise_init
struct ServiceEnv(Copyable):
    var permits: Semaphore
    var audit: Queue[Int]
    var processed: Ref[Int]
    var timed_out: Ref[Int]
    var ready: Deferred[Int]
    var closed: Ref[Bool]


@fieldwise_init
struct AcquireService(OnceUnary):
    var closed: Ref[Bool]
    comptime Arg = NoneType
    comptime Out = IO[ServiceEnv, String]

    def call_once(deinit self, var unit: NoneType) -> IO[ServiceEnv, String]:
        try:
            var env = ServiceEnv(
                Semaphore(2),
                Queue[Int](8),
                Ref(0),
                Ref(0),
                Deferred[Int](),
                self.closed.copy(),
            )
            return IO[ServiceEnv, String].pure(env^)
        except err:
            return IO[ServiceEnv, String].raise_error(String(err))


def release_service(env: ServiceEnv) -> IO[NoneType, String]:
    return env.closed.update[String](mark_true)


@fieldwise_init
struct ReturnInt(OnceUnary):
    var value: Int
    comptime Arg = NoneType
    comptime Out = Int

    def call_once(deinit self, var unit: NoneType) -> Int:
        return self.value


@fieldwise_init
struct ReturnIntAfter(OnceUnary):
    var value: Int
    comptime Arg = NoneType
    comptime Out = IO[Int, String]

    def call_once(deinit self, var unit: NoneType) -> IO[Int, String]:
        return IO[Int, String].pure(self.value)


@fieldwise_init
struct ThenUnit(OnceUnary):
    var next: IO[NoneType, String]
    comptime Arg = NoneType
    comptime Out = IO[NoneType, String]

    def call_once(deinit self, var unit: NoneType) -> IO[NoneType, String]:
        return self.next^


@fieldwise_init
struct RecordAndReturn(OnceUnary):
    var env: ServiceEnv
    var answer: Int
    comptime Arg = NoneType
    comptime Out = IO[Int, String]

    def call_once(deinit self, var unit: NoneType) -> IO[Int, String]:
        var log = self.env.audit.offer[String](self.answer)
        var count = self.env.processed.update[String](bump)
        return log^.flat_map(ThenUnit(count^)).flat_map(ReturnIntAfter(self.answer))


@fieldwise_init
struct ProcessJob(Unary, Copyable):
    """Run one job under the shared Semaphore with a per-job virtual-time timeout."""
    var env: ServiceEnv
    var fast_delay: Duration
    var slow_delay: Duration
    var limit: Duration
    comptime Arg = Int
    comptime Out = IO[Int, String]

    def call(self, var job_id: Int) -> IO[Int, String]:
        var delay = self.slow_delay.copy() if job_id >= 10 else self.fast_delay.copy()
        var answer = job_id * 10
        var work = IO[NoneType, String].sleep(delay).flat_map(
            RecordAndReturn(self.env.copy(), answer)
        )
        var on_timeout = self.env.timed_out.update[String](bump).map(ReturnInt(-job_id))
        var bounded = work^.timeout_to(self.limit.copy(), on_timeout^)
        return self.env.permits.with_permit(bounded^)


@fieldwise_init
struct Heartbeat(OnceUnary):
    var ready: Deferred[Int]
    comptime Arg = NoneType
    comptime Out = IO[Bool, String]

    def call_once(deinit self, var unit: NoneType) -> IO[Bool, String]:
        return self.ready.complete[String](1)


@fieldwise_init
struct RunAfterReady(OnceUnary):
    var env: ServiceEnv
    var jobs: List[Int]
    var fast_delay: Duration
    var slow_delay: Duration
    var limit: Duration
    comptime Arg = Int
    comptime Out = IO[List[Int], String]

    def call_once(deinit self, var ready_val: Int) -> IO[List[Int], String]:
        var worker = ProcessJob(
            self.env.copy(),
            self.fast_delay.copy(),
            self.slow_delay.copy(),
            self.limit.copy(),
        )
        return par_traverse_n(2, self.jobs.copy(), worker^)


@fieldwise_init
struct WaitReadyAndRun(OnceUnary):
    var env: ServiceEnv
    var jobs: List[Int]
    var fast_delay: Duration
    var slow_delay: Duration
    var limit: Duration
    comptime Arg = Fiber[Bool, String]
    comptime Out = IO[List[Int], String]

    def call_once(deinit self, var fiber: Fiber[Bool, String]) -> IO[List[Int], String]:
        return self.env.ready.get[String]().flat_map(
            RunAfterReady(
                self.env.copy(),
                self.jobs.copy(),
                self.fast_delay.copy(),
                self.slow_delay.copy(),
                self.limit.copy(),
            )
        )


@fieldwise_init
struct SuperviseAndRun(OnceUnary):
    var env: ServiceEnv
    var jobs: List[Int]
    var fast_delay: Duration
    var slow_delay: Duration
    var limit: Duration
    comptime Arg = Supervisor[String]
    comptime Out = IO[List[Int], String]

    def call_once(deinit self, var supervisor: Supervisor[String]) -> IO[List[Int], String]:
        var bg = IO[NoneType, String].cede().flat_map(Heartbeat(self.env.ready.copy()))
        var launch = supervisor.supervise(bg^)
        return launch^.flat_map(
            WaitReadyAndRun(
                self.env.copy(),
                self.jobs.copy(),
                self.fast_delay.copy(),
                self.slow_delay.copy(),
                self.limit.copy(),
            )
        )


@fieldwise_init
struct Summary(Copyable, Movable):
    var results: List[Int]
    var processed: Int
    var timed_out: Int
    var queued: Int


@fieldwise_init
struct BuildSummary(OnceUnary):
    var results: List[Int]
    var processed: Int
    var timed_out: Int
    comptime Arg = Int
    comptime Out = Summary

    def call_once(deinit self, var queued: Int) -> Summary:
        return Summary(self.results.copy(), self.processed, self.timed_out, queued)


@fieldwise_init
struct ReadQueueLen(OnceUnary):
    var env: ServiceEnv
    var results: List[Int]
    var processed: Int
    comptime Arg = Int
    comptime Out = IO[Summary, String]

    def call_once(deinit self, var timed_out: Int) -> IO[Summary, String]:
        return self.env.audit.size[String]().map(
            BuildSummary(self.results.copy(), self.processed, timed_out)
        )


@fieldwise_init
struct ReadTimeouts(OnceUnary):
    var env: ServiceEnv
    var results: List[Int]
    comptime Arg = Int
    comptime Out = IO[Summary, String]

    def call_once(deinit self, var processed: Int) -> IO[Summary, String]:
        return self.env.timed_out.get[String]().flat_map(
            ReadQueueLen(self.env.copy(), self.results.copy(), processed)
        )


@fieldwise_init
struct GatherSummary(OnceUnary):
    var env: ServiceEnv
    comptime Arg = List[Int]
    comptime Out = IO[Summary, String]

    def call_once(deinit self, var results: List[Int]) -> IO[Summary, String]:
        return self.env.processed.get[String]().flat_map(
            ReadTimeouts(self.env.copy(), results^)
        )


@fieldwise_init
struct UseService(BorrowOnceCallable):
    var jobs: List[Int]
    var fast_delay: Duration
    var slow_delay: Duration
    var limit: Duration
    comptime Payload = ServiceEnv
    comptime Result = IO[Summary, String]

    def invoke_once(deinit self, ref env: ServiceEnv) -> IO[Summary, String]:
        var batch = Supervisor[String].scoped(
            SuperviseAndRun(
                env.copy(),
                self.jobs.copy(),
                self.fast_delay.copy(),
                self.slow_delay.copy(),
                self.limit.copy(),
            )
        )
        return batch^.flat_map(GatherSummary(env.copy()))


def main() raises:
    var closed = Ref(False)
    var service = Resource[ServiceEnv, String].make(
        IO[NoneType, String].pure(None).flat_map(AcquireService(closed.copy())),
        release_service,
    )
    # Job 12 sleeps for 30s and hits the 50ms timeout; jobs 1, 2, 3 complete in 10ms.
    var jobs: List[Int] = [1, 12, 2, 3]
    var program = service^.use(
        UseService(
            jobs^,
            Duration.milliseconds(10),
            Duration.seconds(30),
            Duration.milliseconds(50),
        )
    )

    # Virtual-time execution: the 30s stalled job finishes in microseconds.
    var control = TestControl(program^)
    control.tick_all()
    var summary = unwrap(control^.results())

    assert_equal(summary.results, [10, -12, 20, 30])
    assert_equal(summary.processed, 3)
    assert_equal(summary.timed_out, 1)
    assert_equal(summary.queued, 3)

    # Confirm the Resource release hook ran after the service finished.
    var check_closed = TestControl(closed.get[String]())
    check_closed.tick_all()
    var is_closed = unwrap(check_closed^.results())
    assert_true(is_closed)

    print("results:", summary.results)
    print("processed:", summary.processed, "timed_out:", summary.timed_out, "queued:", summary.queued)
    print("resource closed:", is_closed)
