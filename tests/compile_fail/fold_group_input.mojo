# error: group_by: key and consumer must borrow the same input
from fp.iteration import count, group_by


def key(x: String) -> Int:
    return x.byte_length()


def make() -> type_of(count()):
    return count()


def main():
    _ = group_by(key, make)
