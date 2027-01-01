# error: no matching method in call to 'map'
from fp.iteration import iterated


def main():
    var offset = 2

    def shift(var value: Int) {imm offset} -> Int:
        return value + offset

    _ = iterated(range(4)).map[shift]()
