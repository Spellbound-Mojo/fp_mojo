# error: @13 invalid call to 'run_lengths': violated constraint
# error: @14 invalid call to 'run_lengths': violated constraint
# error: Equatable
from fp.iteration import iterated, run_lengths


struct NoEquality(Movable):
    var id: Int


def main():
    var values = List[NoEquality]()
    _ = iterated(values^).run_lengths()
    _ = run_lengths(List[NoEquality]())
