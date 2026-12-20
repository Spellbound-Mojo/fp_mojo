# error: invalid call to '__init__': lacking evidence to prove correctness
# error: origin_of(local["element"])
from fp.effects import Reader, asks, run

def project[a: ImmOrigin](ref[a] local: List[Int]) -> type_of(Span(local)):
    def projection(value: Int) {ref local} -> type_of(Span(local)):
        return Span(local)
    var program = asks[Reader[Int]](projection)
    var environment = 1
    return run[Reader[Int]](program^, environment)

def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int, o]:
    var local: List[Int] = [1]
    return project(local)

def main(): pass
