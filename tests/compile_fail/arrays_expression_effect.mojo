# error: map requires a matching non-raising stage
from fp.arrays import Expression, indexed
from fp.functions import as_unary


def fail(var arg: Int32) raises Int32 -> Int32:
    raise arg


def main():
    var xs: List[Int32] = [1]
    _ = Expression(indexed(Span(xs))).map(as_unary(fail))
