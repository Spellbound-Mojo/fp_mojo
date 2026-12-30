# error: aliasing values passed mutably to 'output' argument
from fp.arrays import Executor, indexed


def main() raises:
    var ex = Executor()
    var xs: List[Int32] = [1]
    ex.run_into(indexed(), xs, xs)
