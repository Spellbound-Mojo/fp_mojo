# error: row folds require native scalar leaves
from fp.iteration import sum
from fp.numax import indexed


def label(var x: Int32) -> String:
    return String(x)


def pair() -> type_of(sum[.int32, 1]() & sum[.int32, 1]().map(label)):
    return sum[.int32, 1]() & sum[.int32, 1]().map(label)


def main():
    _ = indexed().fold_rows[pair]()
