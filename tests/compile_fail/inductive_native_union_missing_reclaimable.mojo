# error: must conform to Reclaimable for stack-safe teardown
"""A native `union` conforming to `InductiveUnion` without `Reclaimable` is rejected by `Owned`."""
from std.os import abort
from fp.adt import Cases, InductiveUnion, Owned, Value


@fieldwise_init
struct MissingRecLit(Movable):
    var n: Int


@fieldwise_init
struct MissingRecAdd(Movable):
    var left: Owned[MissingRecUnion]
    var right: Owned[MissingRecUnion]


union MissingRecUnion(InductiveUnion):
    case lit(MissingRecLit)
    case add(MissingRecAdd)

    comptime Cases = Cases[MissingRecLit, MissingRecAdd]
    comptime Child = Owned[Self]

    def tag(self) -> Int:
        match self:
            case .lit(_):
                return 0
            case .add(_):
                return 1

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if i == 0:
            match self:
                case .lit(ref v):
                    return Pointer(to=rebind[Self.Cases.Case[i]](v)).as_imm().unsafe_origin_cast[o]()[]
                case _:
                    abort()
        else:
            match self:
                case .add(ref v):
                    return Pointer(to=rebind[Self.Cases.Case[i]](v)).as_imm().unsafe_origin_cast[o]()[]
                case _:
                    abort()


def main():
    var h = Owned(MissingRecUnion.lit(MissingRecLit(1)))
    _ = h^
