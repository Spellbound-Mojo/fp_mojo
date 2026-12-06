# error: cannot implicitly convert
# error: value to 'String'
from fp.functions import untupled
def fail(var pair: Tuple[Int, Int]) raises Int -> Int: raise pair[0]
def mismatched() raises String: _ = untupled(fail)(1, 2)

def main() raises:
    mismatched()
