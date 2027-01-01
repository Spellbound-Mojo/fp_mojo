# error: must conform to Reclaimable
"""Native `union` implementing `SumView` with a direct `Owned[Self]` case (not wrapped in a struct) must conform to `Reclaimable`."""
from std.os import abort
from fp.adt import Cases, Owned, SumView


union BadDirectNativeU(SumView):
    comptime Cases = Cases[Int, Owned[BadDirectNativeU]]
    case leaf(Int)
    case rec(Owned[BadDirectNativeU])

    def tag(self) -> Int:
        match self:
            case .leaf(_):
                return 0
            case .rec(_):
                return 1

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if i == 0:
            match self:
                case .leaf(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()
        else:
            match self:
                case .rec(ref v):
                    return Self.Cases.project_payload[i](self, v)
                case _:
                    abort()


def main():
    var x = Owned(BadDirectNativeU.leaf(1))
    _ = x^
