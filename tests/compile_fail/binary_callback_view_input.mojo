# error: @8 no matching function
from fp.functions import partial
from fp.iteration import zip_with
def combine(bias: Int, first: String, second: Int) -> Int:
    return bias + first.byte_length() + second
def main():
    var callback = partial(combine, 0)
    _ = zip_with(range(2), range(2), callback)
