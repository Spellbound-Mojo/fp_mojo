"""Deterministic failures and cancellation around an asynchronous submission."""

from std.atomic import Atomic
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true
from std.time import monotonic, sleep
from fp.callables import OnceThunk
from fp.effects import CancellationToken, Deferred, delay, run_io, unsafe_start
from fp.effects._submission import Submission, submit_and_wait


@fieldwise_init
struct Queue(Submission):
    var events: ArcPointer[List[Int]]
    var token: CancellationToken
    var mode: Int
    comptime Failure = Int

    def validate(self) raises Int:
        self.events[].append(1)
        if self.mode == 1:
            raise 11
        if self.mode == 2 or self.mode == 9:
            self.token.cancel()

    def submit(self) raises Int:
        self.events[].append(2)
        if self.mode == 3:
            raise 22
        self.events[].append(3)
        if self.mode == 4 or self.mode == 7:
            raise 33
        self.events[].append(4)
        if self.mode == 5 or self.mode == 10:
            self.token.cancel()

    def complete(self) raises Int:
        self.events[].append(5)
        if self.mode == 6 or self.mode == 7 or self.mode >= 9:
            raise 55
        self.events[].append(6)


def failures() raises:
    for mode in range(11):
        var events = ArcPointer(List[Int]())
        var token = CancellationToken()
        if mode == 8:
            token.cancel()
        var job = Queue(events.copy(), token.copy(), mode)
        var report = submit_and_wait(job, token)
        if mode == 1 or mode == 8:
            assert_true(report.state == .unsubmitted)
        elif mode == 6 or mode == 7 or mode >= 9:
            assert_true(report.state == .unconfirmed)
        else:
            assert_true(report.state == .completed)
        assert_equal(report.quiescent(), mode != 6 and mode != 7 and mode < 9)
        var outcome = report^.into_outcome()
        if mode == 8:
            assert_equal(len(events[]), 0)
        elif mode == 1:
            assert_equal(events[], [1])
        elif mode == 2:
            assert_equal(events[], [1, 5, 6])
        elif mode == 3:
            assert_equal(events[], [1, 2, 5, 6])
        elif mode == 4:
            assert_equal(events[], [1, 2, 3, 5, 6])
        elif mode == 6 or mode == 10:
            assert_equal(events[], [1, 2, 3, 4, 5])
        elif mode == 7:
            assert_equal(events[], [1, 2, 3, 5])
        elif mode == 9:
            assert_equal(events[], [1, 5])
        else:
            assert_equal(events[], [1, 2, 3, 4, 5, 6])
        if mode == 2 or mode == 5 or mode == 8:
            assert_true(not outcome)
        elif mode == 0:
            assert_true(outcome.take().is_ok())
        else:
            var failed = outcome.take()
            var error = failed^._take_err()
            if mode >= 9:
                assert_true(error.canceled)
            var errors = error^.into_errors().into_list()
            if mode == 7:
                assert_equal(errors, [33, 55])
            else:
                assert_equal(errors, [11 if mode == 1 else 22 if mode == 3 else 33 if mode == 4 else 55])


comptime Flag = ArcPointer[Atomic[Int]]


def await_flag(flag: Flag) raises Int:
    var end = monotonic() + 10_000_000_000
    while flag[].load() == 0:
        if monotonic() > end:
            raise 91
        sleep(0.001)


@fieldwise_init
struct Pending(Submission, Movable):
    var entered: Flag
    var allow: Flag
    var releases: Flag
    var ready: Deferred[Int]
    comptime Failure = Int

    def validate(self) raises Int:
        if self.releases[].load() != 0:
            raise 90

    def submit(self) raises Int:
        self.entered[].store(1)

    def complete(self) raises Int:
        await_flag(self.allow)
        var published = run_io(self.ready.complete[Int](42))
        if not published.take()._ok().value:
            raise 92

    def __deinit__(deinit self):
        _ = self.releases[].fetch_add(1)


@fieldwise_init
struct Owner(OnceThunk):
    var pending: Pending
    comptime Out = NoneType
    comptime Error = Int

    def call_once(deinit self) raises Int -> NoneType:
        var done = submit_and_wait(self.pending, CancellationToken())
        if not done.quiescent():
            raise 93
        var result = done.outcome.take()
        if result.is_err():
            raise result._err().value.errors.first()
        return None


def concurrent() raises:
    var entered = ArcPointer(Atomic(Int(0)))
    var allow = ArcPointer(Atomic(Int(0)))
    var releases = ArcPointer(Atomic(Int(0)))
    var ready = Deferred[Int]()
    var owner = Owner(Pending(entered.copy(), allow.copy(), releases.copy(), ready.copy()))
    var worker = unsafe_start(delay[Int](owner^))
    try:
        await_flag(entered)
    except:
        raise Error("submission did not start")
    var a = unsafe_start(ready.get[Int]())
    var b = unsafe_start(ready.get[Int]())
    var canceled = unsafe_start(ready.get[Int]())
    assert_true(not canceled^.cancel())
    # A separate host fiber can complete while the native wait is blocked.
    var other = unsafe_start(ready.try_get[Int]())
    var probe = other^.join()
    assert_true(not probe.take()._ok().value)
    assert_true(not a.done() and not b.done() and not worker.done())
    assert_equal(releases[].load(), 0)
    allow[].store(1)
    var first = a^.join()
    var second = b^.join()
    var finished = worker^.join()
    assert_equal(first.take()._ok().value, 42)
    assert_equal(second.take()._ok().value, 42)
    assert_true(finished.take().is_ok())
    assert_equal(releases[].load(), 1)


def main() raises:
    failures()
    concurrent()
