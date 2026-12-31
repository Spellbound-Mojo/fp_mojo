# error: group_by: incompatible errors
from fp.iteration import count, group_by


def key(x: Int) raises Int -> Int:
    return x


def make() raises StopIteration -> type_of(count()):
    return count()


def main():
    _ = group_by(key, make)
