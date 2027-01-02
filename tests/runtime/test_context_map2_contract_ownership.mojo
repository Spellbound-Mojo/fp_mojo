from context_map2_contract_support import immediate, delayed, Combine, Owner
from fp.algebra import (
    IdentityFamily, IntSumMonoid, IorValidationFamily, OptionalFamily, ResultFamily,
    map2, map2_lazy,
)
from fp.callables import OnceThunk
from fp.data import Both, Ior, Left
from std.memory import ArcPointer
from algebra_support.box import BoxMonad
from std.testing import assert_equal


@fieldwise_init
struct Right(OnceThunk):
    var capture: Owner
    var fail: Bool
    comptime Error = Owner
    comptime Out = Optional[Owner]

    def call_once(deinit self) raises Owner -> Self.Out:
        self.capture.trace[] += "t"
        if self.fail:
            raise Owner(7, self.capture.trace)
        return Optional[Owner]()


def lazy_optional(present: Bool, fail: Bool) -> String:
    var trace = ArcPointer(String())
    var left = Optional(Owner(1, trace)) if present else Optional[Owner]()
    try:
        var output = map2_lazy[OptionalFamily](
            left^, Right(Owner(8, trace), fail), Combine[False](Owner(9, trace)))
        trace[] += "r" if not output else "unexpected"
    except error:
        comptime assert type_of(error) == Owner
        trace[] += "e"
        _ = error^
    return trace[].copy()


def main() raises:
    # 8 is the thunk capture, 9 the combiner, 1 the left value and 7 the error.
    assert_equal(lazy_optional(False, True), "89r")
    assert_equal(lazy_optional(True, False), "t891r")
    assert_equal(lazy_optional(True, True), "t891e7")
    # Accumulation forces the right for diagnostics even without a left
    # payload. Release the skipped combiner before that right payload.
    comptime C = Ior[Int, Owner]
    var trace = ArcPointer(String())
    var combined: C
    try:
        combined = map2[IorValidationFamily[IntSumMonoid]](
            Combine[False](Owner(9, trace)), C(Left(1)), C(Both(2, Owner(4, trace))))
    except error:
        comptime assert type_of(error) == Owner
        raise Error("combiner should have been skipped")
    assert_equal(combined[Left[Int]].value, 3)
    assert_equal(trace[], "94")
    assert_equal(immediate[IdentityFamily,0,False,False](), "c92r3z")
    assert_equal(immediate[IdentityFamily,0,False,True](), "c219e7z")
    assert_equal(immediate[OptionalFamily,1,False,False](), "c92r3z")
    assert_equal(immediate[OptionalFamily,1,False,True](), "c219e7z")
    assert_equal(immediate[OptionalFamily,2,True,True](), "129rz")
    assert_equal(immediate[ResultFamily[String],2,False,False](), "c92r3z")
    assert_equal(immediate[ResultFamily[String],2,False,True](), "c219e7z")
    assert_equal(immediate[ResultFamily[String],0,True,True](), "192rz")
    assert_equal(immediate[BoxMonad,1,False,False](), "c92r3z")
    assert_equal(delayed[True,False](), "dc92r3z")
    assert_equal(delayed[True,True](), "dc219e7z")
    assert_equal(delayed[False,True](), "d192z")
