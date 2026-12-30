# error: invalid call to 'slot': violated constraint
from fp.arrays import slot


def main():
    _ = slot[-1]()
