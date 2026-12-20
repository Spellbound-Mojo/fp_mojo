# error: cannot implicitly convert
# error: origin_of(other["element"])
from fp.functions import kleisli
from fp.iteration import iterated
from fp.algebra import OptionalFamily, ResultFamily
from fp.callables import OnceUnary
from fp.effects import Reader, run
from fp.data import Result, Err
def wrong(owner: List[Int], other: List[Int]) -> Optional[List[type_of(Span(other))]]:
    comptime View = type_of(Span(owner))
    def callback(var value: Int) {owner} -> Optional[Optional[View]]: return Optional(Optional(Span(owner)))
    var chain = kleisli[OptionalFamily](callback)
    return iterated(range(2)).traverse_filter(chain)
def main():
    _ = wrong([1],[2])
