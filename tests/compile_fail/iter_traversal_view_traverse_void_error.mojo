# error: cannot implicitly convert
# error: value to 'String'
from fp.functions import kleisli, flow
from fp.iteration import iterated
from fp.algebra import OptionalFamily, ResultFamily
def callback(var value: Int) raises Int -> Optional[Int]: raise value
def mismatched() raises String:
    var chain = kleisli[OptionalFamily](callback)
    _ = iterated(range(2)).traverse_void(chain)

def main() raises:
    mismatched()
