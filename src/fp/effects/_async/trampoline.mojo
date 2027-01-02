"""Iterative IO run loop, frame stack, and shared child-group coordination state."""
from std.atomic import Atomic, Ordering
from std.builtin.rebind import rebind_var
from std.memory import MutOpaquePointer, OwnedPointer, MaybeUninit, ArcPointer
from std.os import abort
from fp._internal.closable_stack import _ClosableStack, _StackLink, _Linked
from fp._internal.erased import _Erased
from fp._internal.waking import Signal as _Signal
from fp.data import Result, Ok, Err
from fp.effects import IOContext, Outcome, EffectFailure, ExitCase
from fp.effects.outcomes import _failure_as, _finish, _ExitState
from fp.effects._io_core import _settle, _Reporter
from fp.effects.finalization import Poll as _SyncPoll
from .kernel import IORuntimeConfig, Machine, Step, Wait, _Slot, _tick, _report_to_stderr
from .erased import _ErasedMachine
from .finalization import Poll
from .fibers import _FiberRecord, _Scope, _Spawn


# Head and frame kinds.
comptime _EMPTY = 0
comptime _PURE = 1
comptime _FAIL = 2
comptime _LEAF = 3
comptime _DEFER = 4
comptime _BIND = 5
comptime _RECOVER = 6
# Frames from _FINALIZE upward apply to every outcome.
comptime _FINALIZE = 7
comptime _FINISH = 8
comptime _REGION_EXIT = 9
comptime _MASK = 10
comptime _RESTORE = 11

# Run-loop states.
comptime _EVALUATE = 0
comptime _VALUE = 1
comptime _FAILURE = 2
comptime _CANCELED = 3
comptime _WAITING = 4

# Transitions per poll for a context without a root budget, such as a test
# polling an IO directly; roots take theirs from IORuntimeConfig.
comptime _BUDGET = 1024

comptime _Leaf[E: Movable & Deinitable] = _ErasedMachine[_Erased, E]

# A callback receives the run loop through an engine-fixed opaque pointer. Mojo
# 1.2 crashes compiling a stored function type whose signature contains its
# owner (_Frame -> _RunLoop -> _Frame).
comptime _Invoke = def(var _Erased, MutOpaquePointer[_]) thin


def _no_invoke(var callable: _Erased, loop: MutOpaquePointer[_]):
    abort("engine invoked a head without a callback")


struct _Head[E: Movable & Deinitable](Movable):
    """What a program evaluates first: a value, failure, leaf, or factory."""
    var kind: Int
    var box: _Erased
    var invoke: _Invoke

    def __init__(out self):
        self.kind = _EMPTY
        self.box = _Erased()
        self.invoke = _no_invoke

    def __init__(out self, kind: Int, var box: _Erased, invoke: _Invoke = _no_invoke):
        self.kind = kind
        self.box = box^
        self.invoke = invoke

    def take_box(mut self) -> _Erased:
        var box = _Erased()
        swap(box, self.box)
        self.kind = _EMPTY
        return box^


@fieldwise_init
struct _Frame(Movable):
    """One continuation: a bind applied to a value or a recovery applied to a failure."""
    var kind: Int
    var callable: _Erased
    var invoke: _Invoke

    def call(deinit self, loop: MutOpaquePointer[_]):
        self.invoke(self.callable^, loop)

    def take_callable(deinit self) -> _Erased:
        return self.callable^


struct _Frames(Movable):
    """Continuations in application order; the first lives inline."""
    var _first: MaybeUninit[_Frame]
    var _count: Int
    var _rest: List[_Frame]

    def __init__(out self):
        self._first = MaybeUninit[_Frame]()
        self._count = 0
        self._rest = List[_Frame]()

    def __deinit__(deinit self):
        # MaybeUninit of a non-trivial frame must be consumed on every path.
        if self._count:
            self._first^.unsafe_deinit()
        else:
            self._first^.unsafe_forget()

    def append(mut self, var frame: _Frame):
        if self._count:
            self._rest.append(frame^)
        else:
            self._first.unsafe_write(frame^)
        self._count += 1

    def push_onto(deinit self, mut stack: List[_Frame]):
        """Push so that the first continuation to apply ends on top."""
        var rest = self._rest^
        while len(rest):
            stack.append(rest.pop())
        if self._count:
            stack.append(self._first^.unsafe_assume_init())
        else:
            self._first^.unsafe_forget()


struct _Program[E: Movable & Deinitable](Movable):
    var head: _Head[Self.E]
    var frames: _Frames

    def __init__(out self, var head: _Head[Self.E]):
        self.head = head^
        self.frames = _Frames()

    @staticmethod
    def _failed(var failure: EffectFailure[Self.E]) -> Self:
        return Self(_Head[Self.E](_FAIL, _Erased(failure^)))

    def install_into(deinit self, mut loop: _RunLoop[Self.E]):
        loop.head = self.head^
        loop.state = _EVALUATE
        self.frames^.push_onto(loop.frames)


comptime _BuildCleanup[E: Movable & Deinitable] = def(var _Erased, ExitCase[E]) thin -> _Program[E]


def _no_cleanup[E: Movable & Deinitable](var factory: _Erased, exit: ExitCase[E]) -> _Program[E]:
    abort("engine built a cleanup without a factory")


@fieldwise_init
struct _Finalizer[E: Movable & Deinitable](Movable):
    """A cleanup program, or a factory building one from the borrowed exit case."""
    var only_cancel: Bool
    var program: Optional[_Program[Self.E]]
    var factory: _Erased
    var build: _BuildCleanup[Self.E]

    def cleanup(deinit self, exit: ExitCase[Self.E]) -> _Program[Self.E]:
        if self.program:
            return self.program.take()
        return self.build(self.factory^, exit)


@fieldwise_init
struct _Finishing[E: Movable & Deinitable](Movable):
    """The settled body exit retained while its cleanup runs masked."""
    var exit: _ExitState[_Erased, Self.E]
    var previous: Optional[IOContext[Self.E]]

    def complete(deinit self, mut loop: _RunLoop[Self.E], var cleanup: Outcome[_Erased, Self.E], base: IOContext[Self.E]):
        # Body errors precede cleanup errors; settlement uses the restored context.
        var combined = _finish(self.exit^.outcome(), cleanup^)
        loop.override = self.previous^
        loop.protected = False
        loop.switched = True
        if loop.override:
            loop.put_outcome(_settle(combined^, loop.override.value()))
        else:
            loop.put_outcome(_settle(combined^, base))


@fieldwise_init
struct _RegionExit[E: Movable & Deinitable](Movable):
    """Restore the context in effect before a mask or restore region."""
    var previous: Optional[IOContext[Self.E]]
    var protects: Bool

    def complete(deinit self, mut loop: _RunLoop[Self.E]):
        loop.override = self.previous^
        loop.switched = True
        if self.protects:
            # A masked region's success survives cancellation until the next checkpoint.
            loop.protected = True


@fieldwise_init
struct _Restore[E: Movable & Deinitable](Movable):
    """Run a program under a region's previous cancellation state."""
    var poll: Poll[Self.E]
    var program: _Program[Self.E]

    def enter(deinit self, mut loop: _RunLoop[Self.E], context: IOContext[Self.E]):
        loop.frames.append(_Frame(_REGION_EXIT, _Erased(_RegionExit[Self.E](loop.take_override(), False)), _no_invoke))
        loop.override = Optional(self.poll._source._restore(context))
        loop.switched = True
        self.program^.install_into(loop)


struct _RunLoop[E: Movable & Deinitable](Movable):
    """Evaluate heads and deliver outcomes through one explicit frame stack."""
    var state: Int
    var head: _Head[Self.E]
    var value: _Erased
    var failure: Optional[EffectFailure[Self.E]]
    var frames: List[_Frame]
    var leaf: Optional[_Slot[_Leaf[Self.E], _Erased, Self.E]]
    var protected: Bool
    # The masked or restored context of the innermost open region, if any.
    var override: Optional[IOContext[Self.E]]
    var poll: Optional[Poll[Self.E]]
    var switched: Bool
    # Handoffs left before the next cancellation check, and the interval.
    var until_check: Int
    var check_every: Int
    # The fibers this loop started: the ownership scope that drains them, and
    # those started during the current run segment, admitted when it ends.
    var scope: Optional[ArcPointer[_Scope[Self.E]]]
    var pending: List[_Spawn[Self.E]]
    # A terminal step held while the scope's children drain.
    var held: Optional[Step[_Erased, Self.E]]
    # The root's failure reporting, read from the budget's shared, read-only
    # configuration when a segment starts; records started here are fixed to it.
    var report: Bool
    var reporter: _Reporter

    def __init__(out self, var program: _Program[Self.E]):
        self.state = _EVALUATE
        self.head = _Head[Self.E]()
        self.value = _Erased()
        self.failure = None
        self.frames = List[_Frame]()
        self.leaf = None
        self.protected = False
        self.override = None
        self.poll = None
        self.switched = False
        self.until_check = 1
        self.check_every = 1
        self.scope = None
        self.pending = List[_Spawn[Self.E]]()
        self.held = None
        self.report = True
        self.reporter = _report_to_stderr
        program^.install_into(self)

    def spawn(mut self, var program: _Program[Self.E], var record: ArcPointer[_FiberRecord[Self.E]], owner: Optional[ArcPointer[_Scope[Self.E]]] = None) -> ArcPointer[_Scope[Self.E]]:
        """Start a child owned by this loop's scope, or by a supervisor's.

        The child is admitted to the executor when this run segment ends.
        Returns the child's own scope, which owns the fibers it starts. A
        closed owner, a released supervisor's, refuses the child: its record
        completes canceled at once and the program never runs.
        """
        var parent: ArcPointer[_Scope[Self.E]]
        if owner:
            parent = owner.value().copy()
        else:
            if not self.scope:
                self.scope = Optional(ArcPointer(_Scope[Self.E]()))
            parent = self.scope.value().copy()
        var scope = ArcPointer(_Scope[Self.E]())
        if not parent[].adopt(record):
            record[].token.cancel()
            record[].complete(Outcome[_Erased, Self.E]())
            return scope^
        var child = _RunLoop[Self.E](program^)
        child.scope = Optional(scope.copy())
        self.pending.append(_Spawn[Self.E](_Leaf[Self.E](_FiberLoop[Self.E](OwnedPointer(child^))), record^, scope.copy(), parent^))
        return scope^

    def record(self) -> ArcPointer[_FiberRecord[Self.E]]:
        """A new fiber record with the root's reporting configuration, fixed at creation."""
        return _FiberRecord[Self.E].new(self.report, self.reporter)

    def admit(mut self, context: IOContext[Self.E]):
        """Admit the fibers started during this segment, in start order."""
        var pending = List[_Spawn[Self.E]]()
        swap(pending, self.pending)
        pending.reverse()
        while len(pending):
            pending.pop().admit(context)

    def drain(mut self, var step: Optional[Step[_Erased, Self.E]]) -> Step[_Erased, Self.E]:
        """Complete only once this loop's started fibers have completed.

        Given a terminal step, cancels the live children and holds it; given
        none, continues holding. The wait cannot be interrupted, as an owner's
        drain cannot.
        """
        if step:
            if not self.scope or not self.scope.value()[].count():
                return step.take()
            self.scope.value()[].cancel_children()
            self.held = step^
        ref scope = self.scope.value()[]
        var revision = scope.signal.revision()
        if not scope.count():
            return self.held.take()
        var wait = Wait.changed(scope.signal, revision)
        wait._interruptible = False
        return Step[_Erased, Self.E].pending(wait^)

    def take_override(mut self) -> Optional[IOContext[Self.E]]:
        var previous: Optional[IOContext[Self.E]] = None
        swap(previous, self.override)
        return previous^

    def take_outcome(mut self) -> Outcome[_Erased, Self.E]:
        if self.state == _VALUE:
            return Optional(Result[_Erased, EffectFailure[Self.E]](Ok(self.take_value())))
        if self.state == _FAILURE:
            return Optional(Result[_Erased, EffectFailure[Self.E]](Err(self.failure.take())))
        return None

    def put_outcome(mut self, var outcome: Outcome[_Erased, Self.E]):
        if not outcome:
            self.state = _CANCELED
        elif outcome.value().is_ok():
            self.set_value(outcome.take()._take_ok())
        else:
            self.set_failure(outcome.take()._take_err())

    def address(mut self) -> MutOpaquePointer[origin_of(self)]:
        return Pointer(to=self).unsafe_bitcast[NoneType]()

    def take_value(mut self) -> _Erased:
        var value = _Erased()
        swap(value, self.value)
        return value^

    def set_value(mut self, var value: _Erased):
        self.value = value^
        self.state = _VALUE

    def set_failure(mut self, var failure: EffectFailure[Self.E]):
        self.failure = Optional(failure^)
        self.state = _FAILURE

    @always_inline
    def fail_callback(mut self, var error: Self.E):
        self.set_failure(EffectFailure[Self.E]._single(error^))

    def run(mut self, context: IOContext[Self.E]) -> Step[_Erased, Self.E]:
        var budget = _BUDGET
        if context._budget:
            ref shared = context._budget.value()[]
            budget = shared.remaining
            self.check_every = shared.check_threshold
            self.report = shared.report
            self.reporter = shared.reporter
        while True:
            # Region boundaries switch the effective context; reselect it then.
            self.switched = False
            var step: Optional[Step[_Erased, Self.E]]
            if self.override:
                var current = self.override.value().copy()
                step = self.steps(current, context, budget)
            else:
                step = self.steps(context, context, budget)
            if step:
                _publish(context, budget)
                if len(self.pending):
                    self.admit(context)
                return step.take()

    def steps(mut self, context: IOContext[Self.E], base: IOContext[Self.E], mut budget: Int) -> Optional[Step[_Erased, Self.E]]:
        while budget > 0:
            budget -= 1
            if self.state == _EVALUATE:
                self.evaluate(context)
            elif self.state == _VALUE:
                if not len(self.frames):
                    var success: Outcome[_Erased, Self.E] = Optional(Result[_Erased, EffectFailure[Self.E]](Ok(self.take_value())))
                    return Optional(Step[_Erased, Self.E]._make(Optional(success^), Wait(), self.protected))
                var frame = self.frames.pop()
                if frame.kind == _BIND:
                    self.until_check -= 1
                    if self.until_check == 0:
                        self.until_check = self.check_every
                        if context.canceled():
                            # The handoff checkpoint drops the unopened continuation.
                            _ = self.take_value()
                            self.state = _CANCELED
                            continue
                    self.protected = False
                    frame^.call(self.address())
                elif frame.kind >= _FINALIZE:
                    self.unwind(frame^, context, base)
            elif self.state == _FAILURE:
                if not len(self.frames):
                    var failed: Outcome[_Erased, Self.E] = Optional(Result[_Erased, EffectFailure[Self.E]](Err(self.failure.take())))
                    return Optional(Step[_Erased, Self.E]._make(Optional(failed^), Wait(), self.protected))
                var frame = self.frames.pop()
                if frame.kind == _RECOVER and not self.failure.value().canceled:
                    self.until_check -= 1
                    if self.until_check == 0:
                        self.until_check = self.check_every
                        if context.canceled():
                            self.failure.value().canceled = True
                            continue
                    self.protected = False
                    frame^.call(self.address())
                elif frame.kind >= _FINALIZE:
                    self.unwind(frame^, context, base)
            elif self.state == _CANCELED:
                if not len(self.frames):
                    var canceled: Outcome[_Erased, Self.E] = None
                    return Optional(Step[_Erased, Self.E]._make(Optional(canceled^), Wait(), self.protected))
                var frame = self.frames.pop()
                if frame.kind >= _FINALIZE:
                    self.unwind(frame^, context, base)
            else:
                # A nested IO inside the leaf draws from the same root budget,
                # including this transition, so a threshold as small as one
                # still reaches it. The leaf poll counts only if it spent none.
                _publish(base, budget + 1)
                if not _tick(self.leaf.value(), context):
                    # A leaf that is not ready is not polled and counts nothing.
                    budget += 1
                    return Optional(Step[_Erased, Self.E].pending(self.leaf.value().waiting()))
                if base._budget:
                    budget = min(budget, base._budget.value()[].remaining)
                if not self.leaf.value().done():
                    return Optional(Step[_Erased, Self.E].pending(self.leaf.value().waiting()))
                self.finish_leaf()
            if self.switched:
                return None
        return Optional(Step[_Erased, Self.E].pending(Wait()))

    def unwind(mut self, var frame: _Frame, context: IOContext[Self.E], base: IOContext[Self.E]):
        """Apply a frame that every outcome reaches: cleanup or a region exit."""
        var kind = frame.kind
        var box = frame^.take_callable()
        if kind == _FINALIZE:
            self.finalize(box^.take[_Finalizer[Self.E]](), context)
        elif kind == _FINISH:
            var cleanup = self.take_outcome()
            box^.take[_Finishing[Self.E]]().complete(self, cleanup^, base)
        else:
            box^.take[_RegionExit[Self.E]]().complete(self)

    def finalize(mut self, var finalizer: _Finalizer[Self.E], context: IOContext[Self.E]):
        # Settle the body as a scope does, then run cleanup masked with its exact exit.
        var exit = _ExitState[_Erased, Self.E](_settle(self.take_outcome(), context, self.protected))
        if finalizer.only_cancel and not exit.exit.is_canceled():
            self.put_outcome(exit^.outcome())
            return
        var cleanup = finalizer^.cleanup(exit.exit)
        self.frames.append(_Frame(_FINISH, _Erased(_Finishing[Self.E](exit^, self.take_override())), _no_invoke))
        self.override = Optional(context._mask())
        self.switched = True
        cleanup^.install_into(self)

    def evaluate(mut self, context: IOContext[Self.E]):
        var kind = self.head.kind
        if kind == _PURE:
            self.protected = False
            self.set_value(self.head.take_box())
        elif kind == _FAIL:
            self.protected = False
            self.set_failure(self.head.take_box().take[EffectFailure[Self.E]]())
        elif kind == _DEFER:
            if context.canceled():
                _ = self.head.take_box()
                self.state = _CANCELED
                return
            var invoke = self.head.invoke
            invoke(self.head.take_box(), self.address())
        elif kind == _LEAF:
            self.leaf = Optional(_Slot[_Leaf[Self.E], _Erased, Self.E](self.head.take_box().take[_Leaf[Self.E]]()))
            self.state = _WAITING
        elif kind == _MASK:
            if context.canceled():
                _ = self.head.take_box()
                self.state = _CANCELED
                return
            var masked = context._mask()
            self.poll = Optional(Poll[Self.E](_SyncPoll[Self.E](context.copy(), masked._region.value().copy())))
            self.frames.append(_Frame(_REGION_EXIT, _Erased(_RegionExit[Self.E](self.take_override(), True)), _no_invoke))
            self.override = Optional(masked^)
            self.switched = True
            var invoke = self.head.invoke
            invoke(self.head.take_box(), self.address())
        else:
            self.head.take_box().take[_Restore[Self.E]]().enter(self, context)

    def finish_leaf(mut self):
        var step = self.leaf.value().take_step()
        self.leaf = None
        self.protected = step._protected_success
        self.put_outcome(step^._outcome())


def _publish[E: Movable & Deinitable](context: IOContext[E], budget: Int):
    """Return a run loop's unspent transitions to the root budget it shares."""
    if context._budget:
        ref shared = context._budget.value()[]
        shared.consumed += shared.remaining - budget
        shared.remaining = budget


def _loop_at[E: Movable & Deinitable](loop: MutOpaquePointer[_]) -> ref[loop.origin] _RunLoop[E]:
    # The run loop lends its own address; the engine fixes this type.
    return loop.unsafe_bitcast[_RunLoop[E]]()[]


def _take_as[From: Movable & Deinitable, To: Movable & Deinitable](var value: _Erased) -> To:
    """Unbox an erased value and rebind it to the callback's identical argument type.

    Keeping the O0 rebind in its own callee frame lets x86-64 restore %rbp before
    the caller invokes the continuation or allocates; LLVM inlines this at O3
    (modular/modular#7526).
    """
    comptime assert From == To
    return rebind_var[To](value^.take[From]())


def _box_step[V: Movable & Deinitable, E: Movable & Deinitable](var step: Step[V, E]) -> Step[_Erased, E]:
    """Box a step's success value; the caller's type fixes V for unboxing."""
    if not step._completed:
        return Step[_Erased, E].pending(step^._waiting())
    var protected = step._protected_success
    var outcome = step^._outcome()
    if outcome and outcome.value().is_ok():
        var boxed: Outcome[_Erased, E] = Optional(Result[_Erased, EffectFailure[E]](Ok(_Erased(outcome.take()._take_ok()))))
        return Step[_Erased, E]._make(Optional(boxed^), Wait(), protected)
    var failed = _failure_as[_Erased](outcome^)
    return Step[_Erased, E]._make(Optional(failed^), Wait(), protected)



@fieldwise_init
struct _FiberLoop[E: Movable & Deinitable](Machine):
    """A fiber's own run loop, polled through the slot of its task."""
    comptime Value = _Erased
    comptime Error = Self.E
    var loop: OwnedPointer[_RunLoop[Self.E]]

    def poll(mut self, context: IOContext[Self.E]) -> Step[_Erased, Self.E]:
        return self.loop[].run(context)



@always_inline
def _stop_child[E: Movable & Deinitable](record: _FiberRecord[E]):
    """Stop one child of a group: request its cancellation."""
    record.token.cancel()


@always_inline
def _child_wait(signal: _Signal, revision: UInt64, stopping: Bool) -> Wait:
    """Wait for a child's or a group's signal; once stopping, a forwarded request must not wake cleanup that is still draining."""
    var wait = Wait.changed(signal, revision)
    wait._interruptible = not stopping
    return wait^


struct _ParNode(Movable):
    """One child's announcement: its element index, with the stack link embedded once.

    `announced` makes announcing idempotent: the child's finalizer and the
    parent's check of a refused child may both try, and exactly one pushes.
    It orders nothing (the push publishes the node), so it is RELAXED, and a
    party that reads it set leaves without a read-modify-write.
    """
    var link: _StackLink[_ParDone]
    var index: Int
    var announced: Atomic[UInt8]

    def __init__(out self, index: Int):
        self.link = _StackLink[_ParDone]()
        self.index = index
        self.announced = Atomic(UInt8(0))


struct _ParDone(_Linked):
    """A completion stack element: the handle to a child's node."""
    var node: ArcPointer[_ParNode]

    def __init__(out self, var node: ArcPointer[_ParNode]):
        self.node = node^

    def _link_address(self) -> Int:
        return Int(Pointer(to=self.node[].link))


struct _ParGroup(Movable):
    """The completion structure one concurrent loop shares with its children.

    Children announce from their own tasks, possibly on other workers, while
    the parent takes announcements, so every method takes immutable `self`;
    the stack's head lives in its own cache-line allocation and the signal in
    its own cell. Memory ordering:

    - `finished` pushes with the stack's RELEASE install and, when that push
      made the stack non-empty, notifies the signal, whose lock orders the push
      before a waiter's later revision read. Every node on the stack sits above
      the first one since the last take, whose pusher notifies after pushing,
      so a waiter that took before that push sees the revision change.
    - `take` detaches with the stack's ACQUIRE compare-exchange, so a taken
      node's index is visible. A waiter reads the revision first, then takes:
      a push after the take bumps the revision, and `Wait.changed` rechecks it
      when registering, so no announcement is lost.
    - `arrived` is a RELAXED hint read: a stale answer only delays a take to
      the next step, which the signal then guarantees.

    An announcement precedes the child's published outcome (it runs from the
    child's finalizer), so the parent checks the record and waits on its
    signal in the rare case it has not yet completed.
    """
    var signal: _Signal
    var done: _ClosableStack[_ParDone]

    def __init__(out self):
        self.signal = _Signal()
        self.done = _ClosableStack[_ParDone]()

    def finished(self, var node: ArcPointer[_ParNode]):
        """Announce a child's completion once: push its node, then wake the waiter."""
        if node[].announced.load[ordering=Ordering.relaxed]() != 0:
            return
        var idle = UInt8(0)
        if not node[].announced.compare_exchange[failure_ordering=Ordering.relaxed, success_ordering=Ordering.relaxed](idle, UInt8(1)):
            return
        var first = False
        if self.done.push_first(_ParDone(node^), first):
            abort("a concurrent loop's completion stack closed while children ran")
        # Only the push that makes the stack non-empty wakes the waiter, which
        # takes everything at once; later pushes find a wake already sent.
        if first:
            self.signal.notify()

    def take(self) -> List[_ParDone]:
        """Every announcement since the last take, oldest first."""
        return self.done.take_all()

    def arrived(self) -> Bool:
        return not self.done.is_empty()


@fieldwise_init
struct _ParNotice(Movable):
    """What a child's finalizer needs to announce it."""
    var group: ArcPointer[_ParGroup]
    var node: ArcPointer[_ParNode]

    def announce(deinit self):
        self.group[].finished(self.node^)


