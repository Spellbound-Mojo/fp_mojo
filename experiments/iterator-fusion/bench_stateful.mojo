"""Compare lazy prefixes and scans with equivalent single-pass loops."""

from std.builtin.rebind import rebind_var
from std.iter import Iterator
from std.sys import argv
from std.sys.defines import get_defined_int
from std.testing import assert_true
from bench_algebra import mix, paired
from bench_fusion import dense
from fp.iteration import Iter, iterated, sum as total_of


enum Route:
    case direct
    case pulls
    case summed
    case wrapped


def before(x: Int) -> Bool:
    return x < 1 << 19


def advance[shift: Int](var state: Int, var item: Int) -> Int:
    return state ^ (item >> shift)


def project[shift: Int](var state: Int, var item: Int) -> Tuple[Int, Int]:
    var updated = advance[shift](state, item)
    return (updated, updated >> 3)


@inline(.always)
def consume[path: Route, I: Iterator](var items: Iter[I]) -> Int where I.Element == Int:
    comptime if path == .summed:
        return items^.sum()
    elif path == .wrapped:
        return total_of(items^)
    else:
        comptime assert path == .pulls
        var total = 0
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
def outputs[path: Route, shift: Int = 0](n: Int, seed: Int) -> Int:
    comptime if path == .direct:
        var total = 0
        var state = seed
        for i in range(n):
            if dense(i):
                var (next_state, output) = project[shift](state, mix(i))
                state = next_state
                total += output
        return total
    else:
        var scan = iterated(range(n)).filter(dense).map(mix).scan_map(project[shift], seed)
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
            var (next_state, output) = project[0](state, mix(i))
            state = next_state
            total += output
        return total


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 1 << 20
    assert_true(n >= 0)
    paired[prefix[.direct, True], prefix[.summed, True]]("take_while", n)
    paired[prefix[.direct, False], prefix[.summed, False]]("drop_while", n)
    paired[snapshots[.direct], snapshots[.summed]]("scan_left", n)
    paired[outputs[.direct], outputs[.summed]]("scan_map", n)
    paired[window[False], window[True]]("window", n)
    paired[prefix[.direct, True], prefix[.pulls, True]]("take_pulls", n)
    paired[prefix[.direct, False], prefix[.pulls, False]]("drop_pulls", n)
    paired[snapshots[.direct], snapshots[.pulls]]("snapshot_pulls", n)
    paired[outputs[.direct], outputs[.pulls]]("output_pulls", n)
    paired[snapshots[.direct], snapshots[.wrapped]]("snapshot_free", n)
    paired[outputs[.direct], outputs[.wrapped]]("output_free", n)
    # Different thin functions with the same signature share the cursor type.
    # A second manual loop can change inlining in the original two loops.
    comptime if get_defined_int["FP_SHARED_SCANS", 0]() == 1:
        paired[snapshots[.direct, 1], snapshots[.pulls, 1]]("shifted_snapshot_pulls", n)
        paired[outputs[.direct, 1], outputs[.pulls, 1]]("shifted_output_pulls", n)
