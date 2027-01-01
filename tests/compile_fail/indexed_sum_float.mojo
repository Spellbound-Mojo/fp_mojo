# error: indexed sum requires an integral result
from fp import indexed

def main() raises:
    var xs: List[Float32] = [1.0, 2.0]
    _ = indexed().sum().run(xs)
