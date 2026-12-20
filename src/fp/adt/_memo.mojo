"""Shared append-only pointer-keyed memo table and out-of-line lazy handle.

Used by both `fp.matching._engine` and `fp.adt.algorithms` so recursive DAG
matches and folds share one compact memo owner without pulling `Dict` code or
stack space into hot traversal loops.
"""
from std.builtin.rebind import rebind_var
from std.memory.alloc import unsafe_alloc
from std.sys.info import align_of, size_of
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


comptime _MemoWord[memoize: Bool, Word: Value = Int]: Value = Word if memoize else _NoMemo
"""One machine word (default `Int`) when `memoize` is True, or zero bytes (`_NoMemo`) when False."""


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


# ----------------------------------------------------------------- generation-stamped 2-word memo


@always_inline
def _gen_memo_slot(a: UInt64, b: UInt64, shift: Int) -> Int:
    """Fast 2-word hash into a power-of-two table."""
    var z = a * UInt64(0x9E3779B97F4A7C15) ^ b
    return Int(((z ^ (z >> UInt64(30))) * _FIB_MULT) >> UInt64(shift))


@always_inline
def _next_pow2_at_least(n: Int, floor: Int = _MEMO_INIT_CAP) -> Tuple[Int, Int]:
    """Return `(cap, shift)` where `cap = 2^(64 - shift) >= max(n, floor)`."""
    var target = max(n, floor)
    var cap = _MEMO_INIT_CAP
    var shift = _MEMO_INIT_SHIFT
    while cap < target and shift > 1:
        cap *= 2
        shift -= 1
    return (cap, shift)


@always_inline
def _alloc_zero_stamps(cap: Int) -> Pointer[UInt32, MutUntrackedOrigin]:
    var stamps = unsafe_alloc[UInt32](cap)
    for i in range(cap):
        stamps.unsafe_offset(i).unsafe_write(UInt32(0))
    return stamps


struct _GenMemoTable[V: Copyable & Deinitable](Movable):
    """Reusable open-addressed 2-word `(UInt64, UInt64) -> V` table with O(1) generation clear.

    Slot lifecycle:
    - `_stamps[i] == 0`: slot never initialized (no live `V`).
    - `_stamps[i] == _gen`: live entry for the current generation.
    - `0 < _stamps[i] < _gen`: stale entry from an earlier generation; `_vals[i]`
      still holds an initialized `V` and is destroyed before overwrite, grow, or
      table deinit, keeping non-trivial `V` types leak- and ASAN-safe while
      making `clear()` O(1).
    """

    var _ka: Pointer[UInt64, MutUntrackedOrigin]
    var _kb: Pointer[UInt64, MutUntrackedOrigin]
    var _vals: Pointer[Self.V, MutUntrackedOrigin]
    var _stamps: Pointer[UInt32, MutUntrackedOrigin]
    var _cap: Int
    var _len: Int
    var _shift: Int
    var _gen: UInt32

    def __init__(out self, initial_capacity: Int = _MEMO_INIT_CAP):
        var cap_shift = _next_pow2_at_least(initial_capacity)
        self._cap = cap_shift[0]
        self._shift = cap_shift[1]
        self._len = 0
        self._gen = UInt32(1)
        self._ka = unsafe_alloc[UInt64](self._cap)
        self._kb = unsafe_alloc[UInt64](self._cap)
        self._vals = unsafe_alloc[Self.V](self._cap, alignment=align_of[Self.V]())
        self._stamps = _alloc_zero_stamps(self._cap)

    def __deinit__(deinit self):
        for i in range(self._cap):
            if self._stamps.unsafe_offset(i)[] != UInt32(0):
                self._vals.unsafe_offset(i).unsafe_deinit_pointee()
        self._ka.unsafe_free()
        self._kb.unsafe_free()
        self._vals.unsafe_free()
        self._stamps.unsafe_free()

    @always_inline
    def clear(mut self):
        """Empty the table in O(1), keeping its backing capacity."""
        self._len = 0
        if self._gen < UInt32.max:
            self._gen += UInt32(1)
            return
        self._hard_reset()

    @always_inline
    def bytes_used(self) -> Int:
        """Return total heap bytes allocated for the key, stamp, and value arrays."""
        return self._cap * (2 * size_of[UInt64]() + size_of[UInt32]() + size_of[Self.V]())

    @no_inline
    def _hard_reset(mut self):
        for i in range(self._cap):
            if self._stamps.unsafe_offset(i)[] != UInt32(0):
                self._vals.unsafe_offset(i).unsafe_deinit_pointee()
                self._stamps.unsafe_offset(i)[] = UInt32(0)
        self._gen = UInt32(1)

    @no_inline
    def _grow(mut self):
        var old_cap = self._cap
        var old_ka = self._ka
        var old_kb = self._kb
        var old_vals = self._vals
        var old_stamps = self._stamps
        var old_gen = self._gen
        var new_cap = old_cap * 2
        var new_shift = self._shift - 1
        var new_ka = unsafe_alloc[UInt64](new_cap)
        var new_kb = unsafe_alloc[UInt64](new_cap)
        var new_vals = unsafe_alloc[Self.V](new_cap, alignment=align_of[Self.V]())
        var new_stamps = _alloc_zero_stamps(new_cap)
        var mask = new_cap - 1
        for i in range(old_cap):
            var st = old_stamps.unsafe_offset(i)[]
            if st == old_gen:
                var ka = old_ka.unsafe_offset(i)[]
                var kb = old_kb.unsafe_offset(i)[]
                var idx = _gen_memo_slot(ka, kb, new_shift)
                while new_stamps.unsafe_offset(idx)[] != UInt32(0):
                    idx = (idx + 1) & mask
                new_stamps.unsafe_offset(idx)[] = UInt32(1)
                new_ka.unsafe_offset(idx)[] = ka
                new_kb.unsafe_offset(idx)[] = kb
                new_vals.unsafe_offset(idx).unsafe_write(old_vals.unsafe_offset(i).unsafe_take_pointee())
            elif st != UInt32(0):
                old_vals.unsafe_offset(i).unsafe_deinit_pointee()
        old_ka.unsafe_free()
        old_kb.unsafe_free()
        old_vals.unsafe_free()
        old_stamps.unsafe_free()
        self._ka = new_ka
        self._kb = new_kb
        self._vals = new_vals
        self._stamps = new_stamps
        self._cap = new_cap
        self._shift = new_shift
        self._gen = UInt32(1)

    @always_inline
    def _slot(self, a: UInt64, b: UInt64) -> Int:
        """The matching live slot or first vacant slot in this generation."""
        var mask = self._cap - 1
        var idx = _gen_memo_slot(a, b, self._shift)
        while self._stamps.unsafe_offset(idx)[] == self._gen:
            if self._ka.unsafe_offset(idx)[] == a and self._kb.unsafe_offset(idx)[] == b:
                break
            idx = (idx + 1) & mask
        return idx

    @always_inline
    def get(self, a: UInt64, b: UInt64) -> Optional[Self.V]:
        var idx = self._slot(a, b)
        if self._stamps.unsafe_offset(idx)[] == self._gen:
            return Optional(self._vals.unsafe_offset(idx)[].copy())
        return None

    @always_inline
    def contains(self, a: UInt64, b: UInt64) -> Bool:
        return self._stamps.unsafe_offset(self._slot(a, b))[] == self._gen

    @always_inline
    def _store[replace: Bool](mut self, a: UInt64, b: UInt64, var value: Self.V) -> Bool:
        var idx = self._slot(a, b)
        var fresh = self._stamps.unsafe_offset(idx)[] != self._gen
        if not fresh and not replace:
            return False
        if fresh and self._len * 10 >= self._cap * 7:
            self._grow()
            idx = self._slot(a, b)
        # Both stale and replaced entries own an initialized value.
        if self._stamps.unsafe_offset(idx)[] != UInt32(0):
            self._vals.unsafe_offset(idx).unsafe_deinit_pointee()
        if fresh:
            self._stamps.unsafe_offset(idx)[] = self._gen
            self._ka.unsafe_offset(idx)[] = a
            self._kb.unsafe_offset(idx)[] = b
            self._len += 1
        self._vals.unsafe_offset(idx).unsafe_write(value^)
        return fresh

    @always_inline
    def put(mut self, a: UInt64, b: UInt64, var value: Self.V):
        _ = self._store[True](a, b, value^)

    @always_inline
    def insert_if_absent(mut self, a: UInt64, b: UInt64, var value: Self.V) -> Bool:
        return self._store[False](a, b, value^)
