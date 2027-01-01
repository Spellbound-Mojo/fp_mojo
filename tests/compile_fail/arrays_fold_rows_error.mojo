# error: row folds require a non-raising consumer
from fp.arrays import indexed
from fp.iteration import accumulating


def check(var acc: Int32, item: Int32) raises Int32 -> Int32:
    raise item


def make() -> type_of(accumulating(Int32(0), check)):
    return accumulating(Int32(0), check)


def main() raises:
    _ = indexed().fold_rows[make](1)
