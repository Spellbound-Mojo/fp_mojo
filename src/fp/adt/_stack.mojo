"""Pinned small-buffer stack with inline storage and heap spillover.

Used by `fp.adt.algorithms` and `fp.adt.graph` so small and moderate-depth
traversals (including leaves and typical expression depths <= 64) perform zero
heap allocations while deep chains and large graphs grow seamlessly onto the
heap without fixed depth limits.
"""
from std.memory.alloc import unsafe_alloc
from std.sys.info import align_of, size_of
from fp.adt.protocols import Value

comptime _SMALL_STACK_DEFAULT = 64


def _small_inline_cap[T: Value, max_cap: Int = _SMALL_STACK_DEFAULT]() -> Int:
    """Inline element capacity capped at <= 2 KiB of native stack space."""
    comptime sz = size_of[T]()
    comptime if sz == 0:
        return max_cap
    elif sz <= 32:
        return max_cap
    elif sz <= 2048:
        return min(max_cap, 2048 // sz)
    return 0


struct _SmallStack[T: Value, inline_cap: Int = _SMALL_STACK_DEFAULT](Sized):
    """Pinned small-buffer stack: inline stack slab up to `inline_cap`, growing onto the heap beyond.

    Non-`Movable` so `_ptr` pointing into `_inline` stays valid for the stack's
    entire lifetime. `__deinit__` destroys all initialized slots `0.._len` and
    frees `_ptr` only when spilled onto the heap.
    """

    comptime _Align = max(1, align_of[Self.T]())
    comptime _ElemStride = max(
        Self._Align, ((size_of[Self.T]() + Self._Align - 1) // Self._Align) * Self._Align
    )
    comptime _Words = max(1, (Self.inline_cap * Self._ElemStride) // Self._Align)
    var _inline: Array[SIMD[DType.uint8, Self._Align], Self._Words]
    var _ptr: Pointer[Self.T, MutUntrackedOrigin]
    var _len: Int
    var _cap: Int
    var _heap: Bool

    @always_inline
    def __init__(out self):
        self._inline = Array[SIMD[DType.uint8, Self._Align], Self._Words](uninitialized=True)
        self._len = 0
        self._heap = False
        comptime if size_of[Self.T]() == 0:
            self._ptr = Pointer(to=self._inline).unsafe_bitcast[Self.T]().unsafe_origin_cast[MutUntrackedOrigin]()
            self._cap = Int.MAX
        elif Self.inline_cap > 0:
            self._ptr = Pointer(to=self._inline).unsafe_bitcast[Self.T]().unsafe_origin_cast[MutUntrackedOrigin]()
            self._cap = Self.inline_cap
        else:
            self._ptr = Pointer[Self.T, MutUntrackedOrigin](unsafe_from_address=0)
            self._cap = 0

    @always_inline
    def __deinit__(deinit self):
        for i in range(self._len):
            self._ptr.unsafe_offset(i).unsafe_deinit_pointee()
        if self._heap:
            self._ptr.unsafe_free()

    @no_inline
    def _grow(mut self):
        var new_cap = max(32, self._cap * 2)
        var new_ptr = unsafe_alloc[Self.T](new_cap, alignment=align_of[Self.T]())
        for i in range(self._len):
            new_ptr.unsafe_offset(i).unsafe_write(self._ptr.unsafe_offset(i).unsafe_take_pointee())
        if self._heap:
            self._ptr.unsafe_free()
        self._ptr = new_ptr
        self._cap = new_cap
        self._heap = True

    @always_inline
    def push(mut self, var value: Self.T):
        comptime if size_of[Self.T]() > 0:
            if self._len == self._cap:
                self._grow()
        self._ptr.unsafe_offset(self._len).unsafe_write(value^)
        self._len += 1

    @always_inline
    def pop(mut self) -> Self.T:
        self._len -= 1
        return self._ptr.unsafe_offset(self._len).unsafe_take_pointee()

    @always_inline
    def drop(mut self):
        self._len -= 1
        self._ptr.unsafe_offset(self._len).unsafe_deinit_pointee()

    @always_inline
    def shrink(mut self, new_len: Int):
        for i in range(new_len, self._len):
            self._ptr.unsafe_offset(i).unsafe_deinit_pointee()
        self._len = new_len

    @always_inline
    def top(mut self) -> ref[self] Self.T:
        return self._ptr.unsafe_offset(self._len - 1).unsafe_origin_cast[origin_of(self)]()[]

    @always_inline
    def __len__(self) -> Int:
        return self._len

    @always_inline
    def __bool__(self) -> Bool:
        return self._len > 0

    @always_inline
    def span_from(self, base: Int) -> Span[Self.T, origin_of(self)]:
        return Span[Self.T, origin_of(self)](
            unsafe_ptr=self._ptr.unsafe_offset(base).as_imm().unsafe_origin_cast[origin_of(self)](),
            length=self._len - base,
        )

    @always_inline
    def empty_span(self) -> Span[Self.T, origin_of(self)]:
        return Span[Self.T, origin_of(self)](
            unsafe_ptr=self._ptr.as_imm().unsafe_origin_cast[origin_of(self)](),
            length=0,
        )
