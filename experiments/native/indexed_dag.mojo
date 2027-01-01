"""Experimental evaluation of validated binary DAGs with two final roots.

Validate an immutable child-before-parent table before evaluating or uploading.
Every node must be reachable from a final root. The caller retains that table
unchanged through completion. Each algebra is pure and non-raising and must
admit its full intermediate value range. Memoization is per input and algebra.
"""

from std.memory import ImmPointer
from std.builtin.rebind import rebind_var
from max.gpu import global_idx
from fp.adt.graph import GraphView, GraphFoldHandler
from fp.iteration._sources import _IndexedView
from layout import ImmTileTensor, MutTileTensor, row_major


def read_node[V: _IndexedView](view: V, i: Int) -> Tuple[Int32, Int32]:
    comptime assert V.Element == Tuple[Int32, Int32]
    return rebind_var[Tuple[Int32, Int32]](view._read(i))


@fieldwise_init
struct Graph[V: _IndexedView, o: ImmOrigin](GraphView):
    comptime Node = Int
    var view: ImmPointer[Self.V, Self.o]

    def node_key(self, node: Int) -> UInt64:
        return UInt64(node)

    def child_count(self, node: Int) -> Int:
        return 0 if read_node(self.view[], node)[0] == -1 else 2

    def child(self, node: Int, index: Int) -> Int:
        var pair = read_node(self.view[], node)
        return Int(pair[0] if index == 0 else pair[1])


@fieldwise_init
struct Fold[dtype: DType, V: _IndexedView, o: ImmOrigin, operation: def(Bool, Int32, Scalar[dtype], Scalar[dtype], Scalar[dtype]) thin -> Scalar[dtype]](GraphFoldHandler):
    comptime Node = Int
    comptime Result = Scalar[Self.dtype]
    var view: ImmPointer[Self.V, Self.o]
    var input: Self.Result
    var calls: Int

    def fold(mut self, node: Int, state: NoneType, children: Span[Self.Result, _]) -> Self.Result:
        self.calls += 1
        var pair = read_node(self.view[], node)
        var leaf = pair[0] == -1
        return Self.operation(leaf, pair[1], self.input,
                                     0 if leaf else children[0], 0 if leaf else children[1])


def validate[N: Int, V: _IndexedView](view: V) raises:
    comptime assert N >= 2
    if len(view) != N:
        raise Error("topology extent differs from node count")
    var reachable = Array[Bool, N](fill=False)
    reachable[N-1] = True
    reachable[N-2] = True
    for i in range(N-1, -1, -1):
        var pair = read_node(view, i)
        if pair[0] < -1 or (pair[0] >= 0 and (Int(pair[0]) >= i or pair[1] < 0 or Int(pair[1]) >= i)):
            raise Error("invalid topological node")
        if not reachable[i]:
            raise Error("unreachable node")
        if pair[0] >= 0:
            reachable[Int(pair[0])] = True
            reachable[Int(pair[1])] = True


def evaluate[N: Int, dtype: DType, V: _IndexedView, operation: def(Bool, Int32, Scalar[dtype], Scalar[dtype], Scalar[dtype]) thin -> Scalar[dtype]](view: V, input: Scalar[dtype]) -> Tuple[Scalar[dtype], Scalar[dtype]]:
    var memo = Array[Scalar[dtype], N](fill=0)
    for i in range(N):
        var pair = read_node(view, i)
        var leaf = pair[0] == -1
        memo[i] = operation(leaf, pair[1], input,
                                   0 if leaf else memo[Int(pair[0])],
                                   0 if leaf else memo[Int(pair[1])])
    return (memo[N-1], memo[N-2])


comptime Layout = type_of(row_major(Int(1)))
comptime Column = ImmTileTensor[.int32, Layout, ImmAnyOrigin]


@fieldwise_init
struct Columns[lo: ImmOrigin, ro: ImmOrigin](_IndexedView):
    comptime Element = Tuple[Int32, Int32]
    var left: ImmTileTensor[.int32, Layout, Self.lo]
    var right: ImmTileTensor[.int32, Layout, Self.ro]

    def __len__(self) -> Int:
        return Int(self.left.dim[0]())

    def _read(self, i: Int) -> Self.Element:
        return (self.left[i], self.right[i])


def kernel[N: Int, dtype: DType,
           operation: def(Bool, Int32, Scalar[dtype], Scalar[dtype], Scalar[dtype]) thin -> Scalar[dtype],
           input: def(Int) thin -> Scalar[dtype]](left: Column, right: Column, outputs: MutTileTensor[dtype, Layout, MutAnyOrigin], count: Int32):
    var i = global_idx.x
    if i < Int(count):
        var nodes = Columns(left, right)
        var roots = evaluate[N, dtype, type_of(nodes), operation](nodes, input(i))
        outputs[2*i] = roots[0]
        outputs[2*i+1] = roots[1]
