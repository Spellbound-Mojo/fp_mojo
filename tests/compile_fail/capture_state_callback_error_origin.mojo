# error: identical(origin_of(owner["element"]), origin_of(local["element"])) and identical(origin_of(owner["element"]), origin_of(local["element"]))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.data import Capture, Result
from fp.callables import mut_ref, shared_ref
from fp.functions import pipeline
from fp.iteration import iterated

def step(mut state: Int, var value: Int) raises Int -> Int:
    state += value
    if value < 0: raise state
    return state

def view[T: Copyable & Deinitable](mut state: T, var fail: Bool) raises T -> T:
    if fail: raise state.copy()
    return state.copy()
def captured(values: List[Int]) -> type_of(Span(values)):
    comptime V = type_of(Span(values))
    var callback = Capture[V]().stateful(view[V], Span(values))
    var outputs = pipeline[List[Bool]]([True]).map(callback^).get()
    return outputs.pop().swap().get_or(Span(values))
def wrong(owner: List[Int]) -> type_of(Span(owner)):
    var local: List[Int] = [1]
    return captured(local)
def main():
    var owner: List[Int] = [2]
    _ = wrong(owner)
