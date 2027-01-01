"""Compile-time field selection for fixed-arity structural folds and matches."""
from fp.adt.reclaim import _FIELD, _ONE, _is_std_opaque, _shape_of
from fp.adt.protocols import Value


trait _FoldFields:
    """Each fold decides which fields to evaluate before its parent."""

    comptime count: Int
    comptime Case[i: Int]: Value
    comptime Child: Value

    @staticmethod
    def selected[i: Int, f: Int]() -> Bool:
        ...

    @staticmethod
    def arity[i: Int]() -> Int:
        """Count selected direct children, or return -1 for variable arity or a direct-child case."""
        comptime C = Self.Case[i]
        comptime if _shape_of[Self.Child, C]() != _FIELD:
            return -1
        comptime if not reflect[C].is_struct() or _is_std_opaque[C]():
            return 0
        comptime Fs = reflect[C].field_types()
        var n = 0
        comptime for f in range(reflect[C].field_count()):
            comptime if Self.selected[i, f]():
                comptime if _shape_of[Self.Child, Fs[f]]() != _ONE:
                    return -1
                n += 1
        return n

    @staticmethod
    def fixed() -> Bool:
        """A fixed frame stores its next child ordinal in one byte."""
        comptime for i in range(Self.count):
            comptime n = Self.arity[i]()
            comptime if n < 0 or n > 255:
                return False
        return True

    @staticmethod
    def field_at[i: Int, ordinal: Int]() -> Int:
        """The stored field at an ordinal among the selected children."""
        var seen = 0
        comptime for f in range(reflect[Self.Case[i]].field_count()):
            comptime if Self.selected[i, f]():
                if seen == ordinal:
                    return f
                seen += 1
        return -1

    @staticmethod
    def suspending() -> Tuple[Int, Int]:
        """Count of fixed constructors that suspend and the last such tag."""
        var n = 0
        var last = -1
        comptime for i in range(Self.count):
            comptime if Self.arity[i]() > 0:
                n += 1
                last = i
        return (n, last)

    @staticmethod
    def _leaf_mask() -> UInt64:
        var mask = UInt64(0)
        comptime for i in range(Self.count):
            comptime if Self.arity[i]() == 0:
                mask |= UInt64(1) << UInt64(i)
        return mask

    @staticmethod
    @always_inline
    def is_leaf(tag: Int) -> Bool:
        """The caller owns tag validation. Large case lists bypass the mask."""
        comptime if Self.count <= 64:
            comptime mask = Self._leaf_mask()
            return ((mask >> UInt64(tag)) & UInt64(1)) != 0
        else:
            comptime for i in range(Self.count):
                if tag == i:
                    return Self.arity[i]() == 0
            return False
