# error: value to 'String'
# error: cannot implicitly convert
# The callback's exact Int error cannot leave a context that raises String.
from fp.iteration import iterated
def callback(var value: Int) raises Int -> Optional[Int]: raise value
def run() raises String: _ = iterated(range(2)).traverse_void(callback)
def main() raises: run()
