"""Paired integer loops and eager scans, including short and static bounds."""
from std.os import abort
from fp.control import fori_loop, scan, while_loop
from bench_algebra import Workload, mix, paired


@no_inline
def batches[run: Workload](n: Int, seed: Int) -> Int:
    # Keep short calls measurable. Each client receives a fresh runtime seed.
    var checksum = 0
    for batch in range(max(1, 131072 // n)):
        checksum += run(n, seed + batch)
    return checksum


def measure[native: Workload, library: Workload](name: String, n: Int) raises:
    paired[batches[native], batches[library]](name, n)


def advance(var i: Int, var carry: Int) -> Int:
    return mix(carry ^ i)


def running(state: Tuple[Int, Int]) -> Bool:
    return state[0] > 0


def update(var state: Tuple[Int, Int]) -> Tuple[Int, Int]:
    var i = state[0] - 1
    return (i, advance(i, state[1]))


@no_inline
def countdown[library: Bool](n: Int, seed: Int) -> Int:
    var state = (n, seed)
    comptime if library:
        return while_loop(running, update, state)[1]
    else:
        while running(state):
            state = update(state)
        return state[1]


@no_inline
def counted[library: Bool, size: Int = -1, unroll: Int = 1](n: Int, seed: Int) -> Int:
    comptime if not library:
        var carry = seed
        for i in range(n if size < 0 else size):
            carry = advance(i, carry)
        return carry
    elif size < 0:
        return fori_loop[unroll=unroll](0, n, advance, seed)
    else:
        return fori_loop[0, size, unroll=unroll](advance, seed)


def emit_step(var carry: Int, var x: Int) -> Tuple[Int, Int]:
    var value = advance(x, carry)
    return (value, value)


def tick(var carry: Int, var x: Tuple[]) -> Tuple[Int, Int]:
    return emit_step(carry, 1)


@no_inline
def inputs(n: Int) -> List[Int]:
    var xs = List[Int](capacity=n)
    for i in range(n):
        xs.append(i)
    return xs^


@no_inline
def digest(var result: Tuple[Int, List[Int]]) -> Int:
    # Observe every output, including its position in a reverse scan.
    var total = result[0] + len(result[1])
    for i in range(len(result[1])):
        total += (i + 1) * result[1][i]
    return total


@no_inline
def scanned[library: Bool, source: StaticString, size: Int = -1, unroll: Int = 1,
            reserve: Bool = True, reverse_input: Bool = False](n: Int, seed: Int) -> Int:
    comptime reverse = source == "reverse"
    comptime assert source == "none" or source == "list" or reverse or source == "iterator"
    var count = n if size < 0 else size
    var xs = List[Int]()
    # Both iterator clients must collect the entire range before stepping.
    comptime if source == "list" or reverse or (source == "iterator" and not library):
        xs = inputs(count)

    comptime if library:
        # The benchmark harness accepts nonraising workloads. All lengths are valid.
        try:
            comptime if source == "iterator":
                return digest(scan(emit_step, seed, iter(range(count))))
            elif source != "none":
                return digest(scan(emit_step, seed, xs^, reverse=reverse))
            elif size < 0:
                return digest(scan[unroll=unroll](tick, seed, length=count))
            else:
                return digest(scan[static_length=size, unroll=unroll](tick, seed))
        except:
            abort("Unexpected scan length error")
    else:
        comptime if reverse_input:
            xs.reverse()
        var outputs = List[Int](capacity=count) if reserve else List[Int]()
        var carry = seed
        for i in range(count):
            var x: Int
            comptime if source == "none":
                x = 1
            elif reverse or reverse_input:
                x = xs.pop()
            else:
                x = xs[i]
            var pair = emit_step(carry, x)
            carry = pair[0]
            outputs.append(pair[1])
        comptime if reverse:
            outputs.reverse()
        return digest((carry, outputs^))


def main() raises:
    comptime N = 65536
    measure[countdown[False], countdown[True]]("while_8", 8)
    measure[countdown[False], countdown[True]]("while_large", N)
    measure[counted[False], counted[True]]("fori_8", 8)
    measure[counted[False], counted[True]]("fori_large", N)
    measure[counted[False], counted[True]]("fori_tail", N - 1)
    measure[counted[False], counted[True, unroll=4]]("fori_chunk4", N - 1)
    measure[counted[False, 8], counted[True, 8]]("fori_static_8", 8)
    measure[counted[False, 8], counted[True, 8, 0]]("fori_full_8", 8)
    measure[counted[False, N], counted[True, N]]("fori_static_large", N)

    comptime Native = scanned[False, "none"]
    comptime NoInput = scanned[True, "none"]
    measure[Native, NoInput]("scan_8", 8)
    measure[Native, NoInput]("scan_large", N)
    measure[Native, NoInput]("scan_tail", N - 1)
    measure[Native, scanned[True, "none", unroll=4]]("scan_chunk4", N - 1)
    measure[scanned[False, "none", 8], scanned[True, "none", 8]]("scan_static_8", 8)
    measure[scanned[False, "none", 8], scanned[True, "none", 8, 0]]("scan_full_8", 8)
    measure[scanned[False, "none", N], scanned[True, "none", N]]("scan_static_large", N)
    comptime Forward = scanned[True, "list"]
    measure[scanned[False, "list"], Forward]("scan_list", N)
    measure[scanned[False, "reverse"], scanned[True, "reverse"]]("scan_reverse", N)
    measure[scanned[False, "iterator"], scanned[True, "iterator"]]("scan_iterator", N)

    # Change only the native reference, keeping each library client identical.
    measure[scanned[False, "none", reserve=False], NoInput]("scan_grow_8", 8)
    measure[scanned[False, "none", reserve=False], NoInput]("scan_grow", N)
    measure[scanned[False, "list", reverse_input=True], Forward]("scan_pop", N)
    measure[scanned[False, "list", reverse_input=True, reserve=False], Forward](
        "scan_pop_grow", N
    )
