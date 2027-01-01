"""Canonical Mojo 1.3 `Layout`/`alloc`/`dealloc` helpers shared across `fp.adt`."""
from std.memory import Allocation, Layout, alloc, dealloc
from std.memory.alloc import Alignment
from std.sys.info import align_of


@always_inline
def _alloc_aligned[T: AnyType, align: Int = align_of[T]()](length: Int) -> Pointer[T, MutUntrackedOrigin]:
    """Allocate uninitialized storage for `length` elements of `T` aligned to `max(1, align)`."""
    comptime A = Alignment.of_bytes[max(1, align)]()
    return alloc(Layout[T, alignment=A](length=length)).unsafe_leak().unsafe_origin_cast[MutUntrackedOrigin]()


@always_inline
def _dealloc_aligned[T: AnyType, align: Int = align_of[T]()](ptr: Pointer[T, MutUntrackedOrigin], length: Int):
    """Free storage previously allocated by `_alloc_aligned[T, align](length)`."""
    comptime A = Alignment.of_bytes[max(1, align)]()
    dealloc(Allocation[T, alignment=A](unsafe_owned_ptr=ptr, layout=Layout[T, alignment=A](length=length)))
