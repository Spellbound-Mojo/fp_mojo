"""Shared append-only pointer-keyed memo table and out-of-line lazy handle.

Used by both `fp.matching._engine` and `fp.adt.algorithms` so recursive DAG
matches and folds share one compact memo owner without pulling `Dict` code or
stack space into hot traversal loops.
"""
from std.builtin.rebind import rebind_var
from std.memory.alloc import unsafe_alloc
from std.sys.info import align_of
from fp.adt.protocols import Value

comptime _MEMO_INIT_CAP = 64
comptime _MEMO_INIT_SHIFT = 58  # 64 - log2(64)
comptime _FIB_MULT = UInt64(11400714819323198485)


@always_inline
def _memo_slot(key: Int, shift: Int) -> Int:
    """Fibonacci-multiply hash mixing low and shifted bits for both aligned pointers and integer IDs."""
    var k = UInt64(key)
    return Int(((k ^ (k >> UInt64(4))) * _FIB_MULT) >> UInt64(shift))


@always_inline
def _alloc_zero_keys(cap: Int) -> Pointer[Int, MutUntrackedOrigin]:
    var keys = unsafe_alloc[Int](cap)
    for i in range(cap):
        keys.unsafe_offset(i).unsafe_write(0)
    return keys


struct _NoMemo(Copyable, Movable):
    """Zero-size placeholder eliminating memo storage when `memoize == False`."""

    @always_inline
    def __init__(out self):
        pass


comptime _MemoWord[memoize: Bool]: Value = Int if memoize else _NoMemo
"""One machine word (`Int`) when `memoize` is True, or zero bytes (`_NoMemo`) when False."""


struct _MemoTable[V: Copyable & Deinitable](Movable):
    """Append-only open-addressed table keyed by arbitrary `Int` identities (including `0`)."""

    var _keys: Pointer[Int, MutUntrackedOrigin]
    var _vals: Pointer[Self.V, MutUntrackedOrigin]
    var _cap: Int
    var _len: Int
    var _shift: Int
    var _zero: Optional[Self.V]

    def __init__(out self):
        self._cap = _MEMO_INIT_CAP
        self._len = 0
        self._shift = _MEMO_INIT_SHIFT
        self._keys = _alloc_zero_keys(_MEMO_INIT_CAP)
        self._vals = unsafe_alloc[Self.V](_MEMO_INIT_CAP, alignment=align_of[Self.V]())
        self._zero = None

    def __deinit__(deinit self):
        for i in range(self._cap):
            if self._keys.unsafe_offset(i)[] != 0:
                self._vals.unsafe_offset(i).unsafe_deinit_pointee()
        self._keys.unsafe_free()
        self._vals.unsafe_free()

    def _grow(mut self):
        var old_cap = self._cap
        var old_keys = self._keys
        var old_vals = self._vals
        var new_cap = old_cap * 2
        var new_shift = self._shift - 1
        var new_keys = _alloc_zero_keys(new_cap)
        var new_vals = unsafe_alloc[Self.V](new_cap, alignment=align_of[Self.V]())
        var mask = new_cap - 1
        for i in range(old_cap):
            var k = old_keys.unsafe_offset(i)[]
            if k != 0:
                var idx = _memo_slot(k, new_shift)
                while new_keys.unsafe_offset(idx)[] != 0:
                    idx = (idx + 1) & mask
                new_keys.unsafe_offset(idx)[] = k
                new_vals.unsafe_offset(idx).unsafe_write(old_vals.unsafe_offset(i).unsafe_take_pointee())
        old_keys.unsafe_free()
        old_vals.unsafe_free()
        self._keys = new_keys
        self._vals = new_vals
        self._cap = new_cap
        self._shift = new_shift

    def get(self, key: Int) -> Optional[Self.V]:
        if key == 0:
            if self._zero:
                return Optional(self._zero.unsafe_value().copy())
            return None
        var mask = self._cap - 1
        var idx = _memo_slot(key, self._shift)
        while True:
            var k = self._keys.unsafe_offset(idx)[]
            if k == 0:
                return None
            if k == key:
                return Optional(self._vals.unsafe_offset(idx)[].copy())
            idx = (idx + 1) & mask

    def put(mut self, key: Int, var value: Self.V):
        if key == 0:
            self._zero = Optional(value^)
            return
        if self._len * 10 >= self._cap * 7:
            self._grow()
        var mask = self._cap - 1
        var idx = _memo_slot(key, self._shift)
        while True:
            var k = self._keys.unsafe_offset(idx)[]
            if k == 0:
                self._keys.unsafe_offset(idx)[] = key
                self._vals.unsafe_offset(idx).unsafe_write(value^)
                self._len += 1
                return
            if k == key:
                self._vals.unsafe_offset(idx).unsafe_deinit_pointee()
                self._vals.unsafe_offset(idx).unsafe_write(value^)
                return
            idx = (idx + 1) & mask


@no_inline
def _memo_lookup_cold[R: Value, Memo: Copyable & Deinitable](ptr: Int, key: Int) -> Optional[R]:
    var table = Pointer[_MemoTable[Memo], MutUntrackedOrigin](unsafe_from_address=ptr)
    var found = table[].get(key)
    if found:
        return Optional(rebind_var[R](found.take()))
    return None


@no_inline
def _memo_store_cold[R: Value, Memo: Copyable & Deinitable](mut ptr: Int, key: Int, ref value: R):
    if ptr == 0:
        var cell = unsafe_alloc[_MemoTable[Memo]](1, alignment=align_of[_MemoTable[Memo]]())
        cell.unsafe_write(_MemoTable[Memo]())
        ptr = Int(cell)
    var table = Pointer[_MemoTable[Memo], MutUntrackedOrigin](unsafe_from_address=ptr)
    table[].put(key, rebind[Memo](value).copy())


@no_inline
def _memo_free_cold[Memo: Copyable & Deinitable](ptr: Int):
    var table = Pointer[_MemoTable[Memo], MutUntrackedOrigin](unsafe_from_address=ptr)
    table.unsafe_deinit_pointee()
    table.unsafe_free()


struct _LazyMemo[R: Value, Memo: Copyable & Deinitable, memoize: Bool](Movable):
    """Out-of-line lazy memo handle: 0 bytes when unmemoized, 8-byte null pointer until first store."""

    var _ptr: _MemoWord[Self.memoize]

    @always_inline
    def __init__(out self):
        comptime if Self.memoize:
            self._ptr = rebind_var[_MemoWord[Self.memoize]](0)
        else:
            self._ptr = rebind_var[_MemoWord[Self.memoize]](_NoMemo())

    @always_inline
    def __deinit__(deinit self):
        comptime if Self.memoize:
            var p = rebind[Int](self._ptr)
            if p != 0:
                _memo_free_cold[Self.Memo](p)

    @always_inline
    def lookup(self, key: Int) -> Optional[Self.R]:
        comptime if Self.memoize:
            var p = rebind[Int](self._ptr)
            if p != 0:
                return _memo_lookup_cold[Self.R, Self.Memo](p, key)
        return None

    @always_inline
    def store(mut self, key: Int, ref value: Self.R):
        comptime if Self.memoize:
            var p = rebind[Int](self._ptr)
            _memo_store_cold[Self.R, Self.Memo](p, key, value)
            self._ptr = rebind_var[_MemoWord[Self.memoize]](p)
