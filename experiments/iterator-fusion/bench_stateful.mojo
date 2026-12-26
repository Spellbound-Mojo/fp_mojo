"""Compare lazy prefixes and scans with equivalent single-pass loops."""

from std.builtin.rebind import rebind_var
from std.iter import Iterator, next
from std.sys import argv
from std.sys.defines import get_defined_int
from std.testing import assert_true
from bench_algebra import mix, paired_case
from bench_fusion import dense, sparse
from fp.iteration import Iter, iterated, sum as total_of


enum Route:
    case direct
    case pulls
    case summed
    case wrapped
    case first_then_loop
    case each
    case search


enum Selection:
    case all
    case dense
    case sparse


def before(x: Int) -> Bool:
    return x < 1 << 19


def advance[shift: Int](var state: Int, var item: Int) -> Int:
    return state ^ (item >> shift)


def project[shift: Int](var state: Int, var item: Int) -> Tuple[Int, Int]:
    var updated = advance[shift](state, item)
    return (updated, updated >> 3)


def add_output[shift: Int](mut state: Int, mut total: Int, i: Int):
    var (next_state, output) = project[shift](state, mix(i))
    state = next_state
    total += output


@inline(.always)
def consume[path: Route, I: Iterator](var items: Iter[I]) -> Int where I.Element == Int:
    comptime if path == .summed:
        return items^.sum()
    elif path == .wrapped:
        return total_of(items^)
    elif path == .each:
        var total = 0
        def add(var value: Int) {mut total} -> NoneType:
            total += value
            return None
        items^.for_each(add)
        return total
    else:
        comptime assert path == .pulls or path == .first_then_loop
        var total = 0
        comptime if path == .first_then_loop:
            # Include the actual first snapshot in the timed work, even for n = 0.
            try:
                total = rebind_var[Int](next(items))
            except:
                return total
        for var item in items^:
            total += rebind_var[Int](item^)
        return total


@no_inline
def prefix[path: Route, take: Bool](n: Int, seed: Int) -> Int:
    comptime if path == .direct:
        var total = 0
        var dropping = True
        for i in range(seed, seed + n):
            if not dense(i):
                continue
            comptime if take:
                if not before(i):
                    break
            else:
                if dropping and before(i):
                    continue
                dropping = False
            total += mix(i)
        return total
    else:
        var items = iterated(range(seed, seed + n)).filter(dense)
        comptime if take:
            return consume[path](items^.take_while(before).map(mix))
        else:
            return consume[path](items^.drop_while(before).map(mix))


@no_inline
def snapshots[path: Route, shift: Int = 0](n: Int, seed: Int) -> Int:
    comptime if path == .direct:
        var state = seed
        var total = state
        for i in range(n):
            state = advance[shift](state, mix(i))
            total += state
        return total
    else:
        return consume[path](iterated(range(n)).map(mix).scan_left(advance[shift], seed))


@no_inline
def outputs[path: Route, shift: Int = 0, selection: Selection = .dense](n: Int, seed: Int) -> Int:
    comptime accept = sparse if selection == .sparse else dense
    comptime if path == .direct or path == .search:
        var total = 0
        var state = seed
        comptime if path == .search:
            # A pull must find one accepted input before returning to its caller.
            comptime assert selection != .all
            var i = 0
            while i < n:
                while not accept(i):
                    i += 1
                    if i == n:
                        return total
                add_output[shift](state, total, i)
                i += 1
        else:
            for i in range(n):
                if selection == .all or accept(i):
                    add_output[shift](state, total, i)
        return total
    elif selection == .all:
        return consume[path](iterated(range(n)).map(mix).scan_map(project[shift], seed))
    else:
        var scan = iterated(range(n)).filter(accept).map(mix).scan_map(project[shift], seed)
        return consume[path](scan^)


@no_inline
def window[library: Bool](n: Int, seed: Int) -> Int:
    var start = n // 4
    var stop = n - start
    def early(i: Int) {start} -> Bool:
        return i < start
    def inside(i: Int) {stop} -> Bool:
        return i < stop
    comptime if library:
        var items = iterated(range(n)).drop_while(early).take_while(inside)
        return items^.map(mix).scan_map(project[0], seed).sum()
    else:
        var total = 0
        var state = seed
        var dropping = True
        for i in range(n):
            if dropping and early(i):
                continue
            dropping = False
            if not inside(i):
                break
            add_output[0](state, total, i)
        return total


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 1 << 20
    assert_true(n >= 0)
    paired_case["take_while", prefix[.direct, True], prefix[.summed, True]](n)
    paired_case["drop_while", prefix[.direct, False], prefix[.summed, False]](n)
    paired_case["scan_left", snapshots[.direct], snapshots[.summed]](n)
    paired_case["scan_map", outputs[.direct], outputs[.summed]](n)
    paired_case["window", window[False], window[True]](n)
    paired_case["take_pulls", prefix[.direct, True], prefix[.pulls, True]](n)
    paired_case["drop_pulls", prefix[.direct, False], prefix[.pulls, False]](n)
    paired_case["snapshot_pulls", snapshots[.direct], snapshots[.pulls]](n)
    paired_case["output_pulls", outputs[.direct], outputs[.pulls]](n)
    paired_case["snapshot_free", snapshots[.direct], snapshots[.wrapped]](n)
    paired_case["output_free", outputs[.direct], outputs[.wrapped]](n)
    # Different thin functions with the same signature share the cursor type.
    # A second manual loop can change inlining in the original two loops.
    comptime if get_defined_int["FP_SHARED_SCANS", 0]() == 1:
        paired_case["shifted_snapshot_pulls", snapshots[.direct, 1], snapshots[.pulls, 1]](n)
        paired_case["shifted_output_pulls", outputs[.direct, 1], outputs[.pulls, 1]](n)
    comptime if get_defined_int["FP_SCAN_CONTROLS", 0]() == 1:
        paired_case["snapshot_first", snapshots[.direct], snapshots[.first_then_loop]](n)
        paired_case["snapshot_each", snapshots[.direct], snapshots[.each]](n)
        paired_case["output_each", outputs[.direct], outputs[.each]](n)
        paired_case["output_search", outputs[.search], outputs[.pulls]](n)
        paired_case["unfiltered_pulls", outputs[.direct, 0, .all], outputs[.pulls, 0, .all]](n)
        paired_case["sparse_pulls", outputs[.direct, 0, .sparse], outputs[.pulls, 0, .sparse]](n)
        paired_case["sparse_search", outputs[.search, 0, .sparse], outputs[.pulls, 0, .sparse]](n)
        paired_case["sparse_sum", outputs[.direct, 0, .sparse], outputs[.summed, 0, .sparse]](n)
