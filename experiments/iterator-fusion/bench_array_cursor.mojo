"""Measure the cost of moving a lazy Array cursor into a consuming terminal."""

from std.collections import Array
from std.iter import iter
from std.sys import argv
from std.testing import assert_true
from bench_algebra import mix, paired
from fp.iteration import first, iterated, sum as total
from fp.iteration._advance import _Source
from fp.iteration._sources import _array_cursor


enum Storage:
    case raw
    case buffered
    case native
    case indexed


@no_inline
def consume[width: Int, path: Storage, early: Bool](var items: Array[Int, width]) -> Int:
    # A direct terminal can borrow the owning iterator in place. The other
    # routes must carry the cursor across an ownership transfer.
    comptime if path == .raw:
        return finish[early](items^)
    elif path == .buffered:
        return finish[early](iterated(items^))
    elif path == .native:
        # The native owning iterator is only safe to move here because Int
        # has trivial destruction. Never use this control for owned payloads.
        return finish[early](iterated(iter(items^)))
    else:
        return finish[early](iterated(_array_cursor(items^)))


@inline(.always)
def finish[early: Bool, I: Movable & Deinitable](var cursor: I) -> Int where _Source[I].Element == Int and conforms_to(_Source[I].Element, Deinitable):
    comptime if early:
        return rebind[Int](first(cursor^).value())
    else:
        return total(cursor^)


@no_inline
def batch[width: Int, path: Storage, early: Bool](count: Int, seed: Int) -> Int:
    var result = 0
    for base in range(seed, seed + count):
        var items = Array[Int, width](fill_with=lambda (i: Int) {base} -> Int: mix(base + i))
        result += consume[width, path, early](items^)
    return result


def compare[width: Int, early: Bool](elements: Int) raises:
    var batches = max(1, elements // width)
    var label = String(width) + ("_first_" if early else "_sum_")
    comptime for i in range(3):
        comptime path = (Storage.buffered, Storage.native, Storage.indexed)[i]
        comptime name = ("buffered", "native", "indexed")[i]
        paired[batch[width, .raw, early], batch[width, path, early]](label + String(name), batches)


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 1 << 19
    assert_true(n > 0)
    comptime for i in range(4):
        comptime width = (8, 128, 1024, 4096)[i]
        compare[width, False](n)
        compare[width, True](n)
