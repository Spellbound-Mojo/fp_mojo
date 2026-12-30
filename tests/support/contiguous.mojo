"""Detect equal prefixes of a contiguous suffix for the shared run reducer."""

from std.iter import Iterator
from std.builtin.rebind import rebind_var
from std.os import abort
from std.sys.info import size_of
from fp.algebra.monoids import IntSumMonoid
from fp.iteration._advance import _Remaining
from fp.iteration._terminal import _Resumable, _resume_next
from fp.iteration._sources import _ContiguousCursor, _SpanCursor
from fp.iteration.runs import _Runs, _reduce_runs


@inline(.always)
def _equal_prefix[w: SIMDLength, o: ImmOrigin](items: Span[Int, o], key: Int) -> Int:
    # Read only complete packs.
    # Widen native Int values explicitly without recasting their storage.
    if not items or items[0] != key:
        return 0
    var i = 1
    comptime if w > 1:
        comptime assert size_of[Int]() <= size_of[Int64]()
        while i <= len(items) - w:
            var pack = SIMD[DType.int64, w]()
            comptime for lane in range(w):
                pack[lane] = Int64(items[i + lane])
            if not pack.eq(Int64(key)).reduce_and():
                break
            i += w
    while i < len(items) and items[i] == key:
        i += 1
    return i


@fieldwise_init
struct _RunChunks[
    I: _ContiguousCursor,
    read: def(I.Suffix, Int) thin -> Int,
    width: SIMDLength,
    adaptive: Bool,
](Iterator, _Remaining, _Resumable):
    """Feed weighted inputs into the same reduction as run_lengths."""
    comptime Element = Tuple[Int, Int]
    comptime _Output = Self.Element
    # After a miss, leave four packs to scalar traversal. An odd stride
    # avoids repeatedly checking the same offset in power-of-two runs.
    comptime _interval = 4 * Self.width + 1 if Self.adaptive else 1
    var source: Self.I
    var until_probe: Int
    var key: Int

    def _remaining_count(self) -> Optional[Int]:
        var n = len(self.source._suffix())
        return Optional(n) if n <= 1 else None

    @inline(.always)
    def __next__(mut self) raises StopIteration -> Self.Element:
        return _resume_next[Self.Element](self)

    @inline(.always)
    def _drive[E: AnyType, Emit: def(var Self.Element) raises E -> Bool, resume: Bool](
        mut self, mut emit: Emit
    ) raises E -> Bool:
        comptime assert Self.I.Element == Int
        # The reducer can stop or raise on the first item of a new run.
        # Save progress before emitting. Only continuations may be batched.
        var step = self.until_probe
        var key = self.key
        while True:
            for offset in range(step):
                try:
                    key = rebind_var[Int](self.source.__next__())
                except:
                    return True
                self.key = key
                self.until_probe = step - offset - 1
                if not emit((key, 1)):
                    return False
            var count = Self.read(self.source._suffix(), key)
            # A long continuation warrants checking again just after
            # the first key of the next run.
            step = 1 if count >= Self.width else Self._interval
            if count:
                if not self.source._advance(count):
                    abort("invalid contiguous prefix")
                self.until_probe = step
                if not emit((key, count)):
                    return False


# Bind the prefix reader where the span's original element origin is known.
comptime _SpanChunks[w: SIMDLength, o: ImmOrigin, adaptive: Bool] = _RunChunks[
    _SpanCursor[Int, o], _equal_prefix[w, o], w, adaptive
]


def _contiguous_runs[w: SIMDLength, o: ImmOrigin, adaptive: Bool = False](
    var source: _SpanCursor[Int, o]
) -> _Runs[Int, IntSumMonoid, _SpanChunks[w, o, adaptive]]:
    # Pull one key before the first probe. Its value replaces the initial zero.
    return _reduce_runs[Int, IntSumMonoid](_SpanChunks[w, o, adaptive](source^, 1, 0))
