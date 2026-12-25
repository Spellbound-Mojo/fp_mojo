# error: selection requires 8-, 16- or 32-bit integers
from fp.iteration._selection import _Equal, _Keep, _Rule


def main():
    _ = _Rule(_Equal(Int64(0)), _Keep[.int64]())
