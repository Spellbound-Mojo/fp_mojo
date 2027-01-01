"""Pinned traversal storage shared by ADT algorithms, graph views and matching."""
from std.sys.info import align_of, size_of
from fp.adt._alloc import _alloc_aligned, _dealloc_aligned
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


struct _PinnedStack[T: Value, inline_cap: Int, growing: Bool](Sized):
    """Own the initialized prefix of one aligned slab.

    The stack cannot move because its pointer can address its own inline
    storage. Exact callers prove a maximum depth before construction. Only
    growing callers check capacity on each push. A capacity larger than the
    inline slab always denotes an owned allocation.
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

    @always_inline
    def __init__(out self) where Self.growing:
        self = Self(0)

    @always_inline
    def __init__(out self, max_len: Int):
        self._inline = Array[SIMD[DType.uint8, Self._Align], Self._Words](uninitialized=True)
        self._len = 0
        self._cap = Self.inline_cap
        self._ptr = Pointer(to=self._inline).unsafe_bitcast[Self.T]().unsafe_origin_cast[MutUntrackedOrigin]()
        comptime if size_of[Self.T]() > 0:
            if max_len > Self.inline_cap:
                self._ptr = _alloc_aligned[Self.T, Self._Align](max_len)
                self._cap = max_len

    @always_inline
    def __deinit__(deinit self):
        self.shrink(0)
        self._free_heap()

    @always_inline
    def _free_heap(self):
        if self._cap > Self.inline_cap:
            _dealloc_aligned[Self.T, Self._Align](self._ptr, self._cap)

    @no_inline
    def _grow(mut self):
        var new_cap = max(32, self._cap * 2)
        var new_ptr = _alloc_aligned[Self.T, Self._Align](new_cap)
        for i in range(self._len):
            new_ptr.unsafe_offset(i).unsafe_write(self._ptr.unsafe_offset(i).unsafe_take_pointee())
        self._free_heap()
        self._ptr = new_ptr
        self._cap = new_cap

    @always_inline
    def push(mut self, var value: Self.T):
        comptime if Self.growing and size_of[Self.T]() > 0:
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
    def unsafe_get(self, index: Int) -> ref[self] Self.T:
        return self._ptr.unsafe_offset(index).as_imm().unsafe_origin_cast[origin_of(self)]()[]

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


comptime _SmallStack[T: Value, inline_cap: Int = _SMALL_STACK_DEFAULT] = _PinnedStack[T, inline_cap, True]
comptime _ExactStack[T: Value, inline_cap: Int] = _PinnedStack[T, inline_cap, False]
