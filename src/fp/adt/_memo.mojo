"""Shared append-only pointer-keyed memo table and out-of-line lazy handle.

Used by both `fp.matching._engine` and `fp.adt.algorithms` so recursive DAG
matches and folds share one compact memo owner without pulling `Dict` code or
stack space into hot traversal loops.
"""
from std.builtin.rebind import rebind_var
from std.memory import unsafe_memset_zero
from std.sys.info import size_of
from fp.adt._alloc import _alloc_aligned, _dealloc_aligned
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
def _alloc_zeroed[T: AnyType](cap: Int) -> Pointer[T, MutUntrackedOrigin]:
    """Allocate cap elements of a type whose zero bit pattern is valid."""
    var storage = _alloc_aligned[T](cap)
    unsafe_memset_zero(storage, cap)
    return storage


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
        self._keys = _alloc_zeroed[Int](_MEMO_INIT_CAP)
        self._vals = _alloc_aligned[Self.V](_MEMO_INIT_CAP)
        self._zero = None

    def __deinit__(deinit self):
        for i in range(self._cap):
            if self._keys.unsafe_offset(i)[] != 0:
                self._vals.unsafe_offset(i).unsafe_deinit_pointee()
        _dealloc_aligned[Int](self._keys, self._cap)
        _dealloc_aligned[Self.V](self._vals, self._cap)

    def _grow(mut self):
        var old_cap = self._cap
        var old_keys = self._keys
        var old_vals = self._vals
        var new_cap = old_cap * 2
        var new_shift = self._shift - 1
        var new_keys = _alloc_zeroed[Int](new_cap)
        var new_vals = _alloc_aligned[Self.V](new_cap)
        var mask = new_cap - 1
        for i in range(old_cap):
            var k = old_keys.unsafe_offset(i)[]
            if k != 0:
                var idx = _memo_slot(k, new_shift)
                while new_keys.unsafe_offset(idx)[] != 0:
                    idx = (idx + 1) & mask
                new_keys.unsafe_offset(idx)[] = k
                new_vals.unsafe_offset(idx).unsafe_write(old_vals.unsafe_offset(i).unsafe_take_pointee())
        _dealloc_aligned[Int](old_keys, old_cap)
        _dealloc_aligned[Self.V](old_vals, old_cap)
        self._keys = new_keys
        self._vals = new_vals
        self._cap = new_cap
        self._shift = new_shift

    @always_inline
    def _slot(self, key: Int) -> Int:
        """Find a nonzero key or the first vacancy in its probe chain."""
        var mask = self._cap - 1
        var idx = _memo_slot(key, self._shift)
        while True:
            var k = self._keys.unsafe_offset(idx)[]
            if k == 0 or k == key:
                return idx
            idx = (idx + 1) & mask

    def get(self, key: Int) -> Optional[Self.V]:
        if key == 0:
            if self._zero:
                return Optional(self._zero.unsafe_value().copy())
            return None
        var idx = self._slot(key)
        if self._keys.unsafe_offset(idx)[] == 0:
            return None
        return Optional(self._vals.unsafe_offset(idx)[].copy())

    def put(mut self, key: Int, var value: Self.V):
        if key == 0:
            self._zero = Optional(value^)
            return
        if self._len * 10 >= self._cap * 7:
            self._grow()
        var idx = self._slot(key)
        if self._keys.unsafe_offset(idx)[] == 0:
            self._keys.unsafe_offset(idx)[] = key
            self._len += 1
        else:
            self._vals.unsafe_offset(idx).unsafe_deinit_pointee()
        self._vals.unsafe_offset(idx).unsafe_write(value^)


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
        var cell = _alloc_aligned[_MemoTable[Memo]](1)
        cell.unsafe_write(_MemoTable[Memo]())
        ptr = Int(cell)
    var table = Pointer[_MemoTable[Memo], MutUntrackedOrigin](unsafe_from_address=ptr)
    table[].put(key, rebind[Memo](value).copy())


@no_inline
def _memo_free_cold[Memo: Copyable & Deinitable](ptr: Int):
    var table = Pointer[_MemoTable[Memo], MutUntrackedOrigin](unsafe_from_address=ptr)
    table.unsafe_deinit_pointee()
    _dealloc_aligned[_MemoTable[Memo]](table, 1)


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


comptime _STAMP_INIT = UInt32(1) << 31
"""Bit 31 of `_stamps[i]`: `_vals[i]` holds an initialized `V` that must be destroyed before overwrite/free."""
comptime _STAMP_VISITING = UInt32(1) << 30
"""Bit 30 of `_stamps[i]`: active recursion-stack marker for cycle detection in the current generation."""
comptime _STAMP_GEN_MASK = _STAMP_VISITING - UInt32(1)
"""Bits 0..29 of `_stamps[i]`: generation counter (`1 .. 1,073,741,823`)."""


struct _GenMemoTable[V: Copyable & Deinitable](Movable):
    """Reusable open-addressed 2-word `(UInt64, UInt64) -> V` table with O(1) generation clear and cycle flags.

    Slot lifecycle (`st = _stamps[i]`):
    - `st == 0`: never initialized (no live `V`).
    - `(st & _STAMP_INIT) != 0`: `_vals[i]` holds an initialized `V` (destroyed
      before overwrite, grow, hard reset, or table deinit).
    - `(st & _STAMP_GEN_MASK) == _gen`: active slot in the current generation;
      if `(st & _STAMP_VISITING) != 0`, the entry is currently in-progress on
      the traversal stack (used to detect cycles in O(1)); otherwise `_vals[i]`
      holds the completed memoized value.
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
        self._ka = _alloc_aligned[UInt64](self._cap)
        self._kb = _alloc_aligned[UInt64](self._cap)
        self._vals = _alloc_aligned[Self.V](self._cap)
        self._stamps = _alloc_zeroed[UInt32](self._cap)

    def __deinit__(deinit self):
        for i in range(self._cap):
            if (self._stamps.unsafe_offset(i)[] & _STAMP_INIT) != UInt32(0):
                self._vals.unsafe_offset(i).unsafe_deinit_pointee()
        _dealloc_aligned[UInt64](self._ka, self._cap)
        _dealloc_aligned[UInt64](self._kb, self._cap)
        _dealloc_aligned[Self.V](self._vals, self._cap)
        _dealloc_aligned[UInt32](self._stamps, self._cap)

    @always_inline
    def clear(mut self):
        """Empty the table in O(1), keeping its backing capacity."""
        self._len = 0
        if self._gen < _STAMP_GEN_MASK:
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
            var st = self._stamps.unsafe_offset(i)[]
            if (st & _STAMP_INIT) != UInt32(0):
                self._vals.unsafe_offset(i).unsafe_deinit_pointee()
            if st != UInt32(0):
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
        var new_ka = _alloc_aligned[UInt64](new_cap)
        var new_kb = _alloc_aligned[UInt64](new_cap)
        var new_vals = _alloc_aligned[Self.V](new_cap)
        var new_stamps = _alloc_zeroed[UInt32](new_cap)
        var mask = new_cap - 1
        for i in range(old_cap):
            var st = old_stamps.unsafe_offset(i)[]
            var live = (st & _STAMP_GEN_MASK) == old_gen
            var has_init = (st & _STAMP_INIT) != UInt32(0)
            var visiting = (st & _STAMP_VISITING) != UInt32(0)
            if live:
                var ka = old_ka.unsafe_offset(i)[]
                var kb = old_kb.unsafe_offset(i)[]
                var idx = _gen_memo_slot(ka, kb, new_shift)
                while (new_stamps.unsafe_offset(idx)[] & _STAMP_GEN_MASK) == UInt32(1):
                    idx = (idx + 1) & mask
                new_ka.unsafe_offset(idx)[] = ka
                new_kb.unsafe_offset(idx)[] = kb
                if visiting:
                    new_stamps.unsafe_offset(idx)[] = UInt32(1) | _STAMP_VISITING
                    if has_init:
                        old_vals.unsafe_offset(i).unsafe_deinit_pointee()
                else:
                    new_stamps.unsafe_offset(idx)[] = UInt32(1) | _STAMP_INIT
                    new_vals.unsafe_offset(idx).unsafe_write(old_vals.unsafe_offset(i).unsafe_take_pointee())
            elif has_init:
                old_vals.unsafe_offset(i).unsafe_deinit_pointee()
        _dealloc_aligned[UInt64](old_ka, old_cap)
        _dealloc_aligned[UInt64](old_kb, old_cap)
        _dealloc_aligned[Self.V](old_vals, old_cap)
        _dealloc_aligned[UInt32](old_stamps, old_cap)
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
        while (self._stamps.unsafe_offset(idx)[] & _STAMP_GEN_MASK) == self._gen:
            if self._ka.unsafe_offset(idx)[] == a and self._kb.unsafe_offset(idx)[] == b:
                break
            idx = (idx + 1) & mask
        return idx

    @always_inline
    def get(self, a: UInt64, b: UInt64) -> Optional[Self.V]:
        var idx = self._slot(a, b)
        var st = self._stamps.unsafe_offset(idx)[]
        if (st & _STAMP_GEN_MASK) == self._gen and (st & _STAMP_VISITING) == UInt32(0):
            return Optional(self._vals.unsafe_offset(idx)[].copy())
        return None

    @always_inline
    def contains(self, a: UInt64, b: UInt64) -> Bool:
        var st = self._stamps.unsafe_offset(self._slot(a, b))[]
        return (st & _STAMP_GEN_MASK) == self._gen and (st & _STAMP_VISITING) == UInt32(0)

    @always_inline
    def is_visiting(self, a: UInt64, b: UInt64) -> Bool:
        var st = self._stamps.unsafe_offset(self._slot(a, b))[]
        return (st & _STAMP_GEN_MASK) == self._gen and (st & _STAMP_VISITING) != UInt32(0)

    @always_inline
    def mark_visiting(mut self, a: UInt64, b: UInt64) -> Bool:
        """Mark `(a, b)` as in-progress; returns False if already visiting (cycle)."""
        var idx = self._slot(a, b)
        var st = self._stamps.unsafe_offset(idx)[]
        var live = (st & _STAMP_GEN_MASK) == self._gen
        if live:
            if (st & _STAMP_VISITING) != UInt32(0):
                return False
            return True
        if self._len * 10 >= self._cap * 7:
            self._grow()
            idx = self._slot(a, b)
            st = self._stamps.unsafe_offset(idx)[]
        self._ka.unsafe_offset(idx)[] = a
        self._kb.unsafe_offset(idx)[] = b
        self._stamps.unsafe_offset(idx)[] = (st & _STAMP_INIT) | _STAMP_VISITING | self._gen
        self._len += 1
        return True

    @no_inline
    def clear_all_visiting(mut self):
        """Remove all in-progress visiting markers on error unwind, preserving completed entries."""
        var old_cap = self._cap
        var old_ka = self._ka
        var old_kb = self._kb
        var old_vals = self._vals
        var old_stamps = self._stamps
        var old_gen = self._gen
        var new_ka = _alloc_aligned[UInt64](old_cap)
        var new_kb = _alloc_aligned[UInt64](old_cap)
        var new_vals = _alloc_aligned[Self.V](old_cap)
        var new_stamps = _alloc_zeroed[UInt32](old_cap)
        var mask = old_cap - 1
        var kept = 0
        for i in range(old_cap):
            var st = old_stamps.unsafe_offset(i)[]
            var live = (st & _STAMP_GEN_MASK) == old_gen
            var has_init = (st & _STAMP_INIT) != UInt32(0)
            var visiting = (st & _STAMP_VISITING) != UInt32(0)
            if live and not visiting:
                var ka = old_ka.unsafe_offset(i)[]
                var kb = old_kb.unsafe_offset(i)[]
                var idx = _gen_memo_slot(ka, kb, self._shift)
                while (new_stamps.unsafe_offset(idx)[] & _STAMP_GEN_MASK) == UInt32(1):
                    idx = (idx + 1) & mask
                new_ka.unsafe_offset(idx)[] = ka
                new_kb.unsafe_offset(idx)[] = kb
                new_stamps.unsafe_offset(idx)[] = UInt32(1) | _STAMP_INIT
                new_vals.unsafe_offset(idx).unsafe_write(old_vals.unsafe_offset(i).unsafe_take_pointee())
                kept += 1
            elif has_init:
                old_vals.unsafe_offset(i).unsafe_deinit_pointee()
        _dealloc_aligned[UInt64](old_ka, old_cap)
        _dealloc_aligned[UInt64](old_kb, old_cap)
        _dealloc_aligned[Self.V](old_vals, old_cap)
        _dealloc_aligned[UInt32](old_stamps, old_cap)
        self._ka = new_ka
        self._kb = new_kb
        self._vals = new_vals
        self._stamps = new_stamps
        self._len = kept
        self._gen = UInt32(1)

    @always_inline
    def _store[replace: Bool](mut self, a: UInt64, b: UInt64, var value: Self.V) -> Bool:
        var idx = self._slot(a, b)
        var st = self._stamps.unsafe_offset(idx)[]
        var live = (st & _STAMP_GEN_MASK) == self._gen
        var visiting = live and (st & _STAMP_VISITING) != UInt32(0)
        if live and not visiting and not replace:
            return False
        if not live and self._len * 10 >= self._cap * 7:
            self._grow()
            idx = self._slot(a, b)
            st = self._stamps.unsafe_offset(idx)[]
        if (st & _STAMP_INIT) != UInt32(0):
            self._vals.unsafe_offset(idx).unsafe_deinit_pointee()
        if not live:
            self._ka.unsafe_offset(idx)[] = a
            self._kb.unsafe_offset(idx)[] = b
            self._len += 1
        self._stamps.unsafe_offset(idx)[] = self._gen | _STAMP_INIT
        self._vals.unsafe_offset(idx).unsafe_write(value^)
        return not live or visiting

    @always_inline
    def put(mut self, a: UInt64, b: UInt64, var value: Self.V):
        _ = self._store[True](a, b, value^)

    @always_inline
    def insert_if_absent(mut self, a: UInt64, b: UInt64, var value: Self.V) -> Bool:
        return self._store[False](a, b, value^)


@no_inline
def _gen_lookup_cold[V: Copyable & Deinitable](ptr: Int, a: UInt64, b: UInt64) -> Optional[V]:
    var table = Pointer[_GenMemoTable[V], MutUntrackedOrigin](unsafe_from_address=ptr)
    return table[].get(a, b)


@no_inline
def _gen_insert_if_absent_cold[V: Copyable & Deinitable](mut ptr: Int, a: UInt64, b: UInt64, var value: V) -> Bool:
    if ptr == 0:
        var cell = _alloc_aligned[_GenMemoTable[V]](1)
        cell.unsafe_write(_GenMemoTable[V]())
        ptr = Int(cell)
    var table = Pointer[_GenMemoTable[V], MutUntrackedOrigin](unsafe_from_address=ptr)
    return table[].insert_if_absent(a, b, value^)


@no_inline
def _gen_put_cold[V: Copyable & Deinitable](mut ptr: Int, a: UInt64, b: UInt64, var value: V):
    if ptr == 0:
        var cell = _alloc_aligned[_GenMemoTable[V]](1)
        cell.unsafe_write(_GenMemoTable[V]())
        ptr = Int(cell)
    var table = Pointer[_GenMemoTable[V], MutUntrackedOrigin](unsafe_from_address=ptr)
    table[].put(a, b, value^)


@no_inline
def _gen_free_cold[V: Copyable & Deinitable](ptr: Int):
    var table = Pointer[_GenMemoTable[V], MutUntrackedOrigin](unsafe_from_address=ptr)
    table.unsafe_deinit_pointee()
    _dealloc_aligned[_GenMemoTable[V]](table, 1)


struct _LazyGenMemo[V: Copyable & Deinitable, memoize: Bool](Movable):
    """Out-of-line lazy 2-word memo handle: 0 bytes when disabled, null pointer until first insert."""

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
                _gen_free_cold[Self.V](p)

    @always_inline
    def get(self, a: UInt64, b: UInt64) -> Optional[Self.V]:
        comptime if Self.memoize:
            var p = rebind[Int](self._ptr)
            if p != 0:
                return _gen_lookup_cold[Self.V](p, a, b)
        return None

    @always_inline
    def put(mut self, a: UInt64, b: UInt64, var value: Self.V):
        comptime if Self.memoize:
            var p = rebind[Int](self._ptr)
            _gen_put_cold[Self.V](p, a, b, value^)
            self._ptr = rebind_var[_MemoWord[Self.memoize]](p)

    @always_inline
    def insert_if_absent(mut self, a: UInt64, b: UInt64, var value: Self.V) -> Bool:
        comptime if Self.memoize:
            var p = rebind[Int](self._ptr)
            var fresh = _gen_insert_if_absent_cold[Self.V](p, a, b, value^)
            self._ptr = rebind_var[_MemoWord[Self.memoize]](p)
            return fresh
        return True
