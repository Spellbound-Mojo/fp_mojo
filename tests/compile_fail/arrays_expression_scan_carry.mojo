# error: invalid call to 'scan': value passed to 'step' cannot be converted
from fp.arrays import scan


def inconsistent(var carry: Int, var value: Int) -> Tuple[Float64, Int]:
    return (Float64(carry), value)


def main():
    _ = scan[inconsistent](1)
