# error: stage: fp. is reserved for library stages
from fp.arrays import stage


def custom(var x: Int32) -> Int32:
    return x


def main():
    _ = stage[custom, name="fp.square"]()
