# error: selection requires 8-, 16- or 32-bit integers
from fp.iteration._selection import _Less, _Keep, _Rule


def main():
    _ = _Rule(_Less(Float32(3.0)), _Keep[.float32]())
