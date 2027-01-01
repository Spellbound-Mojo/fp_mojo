# error: uses fp.when (Guarded); consuming OwnedNode rewrites require when_owned (GuardedMove)
"""Passing `fp.when` to consuming `fp.rewrite` on `OwnedNode[F]` produces a clear diagnostic."""
import fp
from fp.adt import Cases, Data, OwnedNode, Value


@fieldwise_init
struct RwLit(Copyable):
    var value: Int


@fieldwise_init
struct RwNeg[R: Value](Movable):
    var inner: Self.R


struct RwData(Data):
    comptime Layer[R: Value] = Cases[RwLit, RwNeg[R]]


def _is_neg_lit(n: RwNeg[OwnedNode[RwData]]) -> Bool:
    return n.inner.isa[RwLit]()


def _keep_zero(n: RwNeg[OwnedNode[RwData]]) -> OwnedNode[RwData]:
    return OwnedNode[RwData](RwLit(0))


def main():
    var x: OwnedNode[RwData] = RwNeg[OwnedNode[RwData]](RwLit(5))
    _ = fp.rewrite(x^, fp.when[_is_neg_lit, _keep_zero])
