# error: @11 no matching method in call to 'filter'
# error: @12 no matching method in call to 'filter'
from fp.iteration import iterated


@fieldwise_init
struct IteratedCandidate(Movable):
    var value: Int

def main():
    _ = iterated(List[IteratedCandidate]()).filter(lambda (var x) -> Bool: x.value > 0)
    _ = iterated(range(3)).filter(lambda (x) raises Error -> Bool: x > 0)
