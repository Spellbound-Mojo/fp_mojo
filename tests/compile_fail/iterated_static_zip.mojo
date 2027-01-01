# error: no matching method in call to 'zip_with'
from fp.iteration import iterated


def combine(var n: Int, var word: String) -> Int:
    return n + word.byte_length()


def main():
    _ = iterated(range(4)).zip_with[combine](range(3))
