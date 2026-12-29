from fp.arrays import Expression, indexed
from fp.functions import as_binary, as_unary


def widen(var x: Int16) -> Int32:
    return Int32(x)


def difference(var x: Int32, var y: Int32) -> Int32:
    return x - y


def positive(var x: Int32) -> Bool:
    return x > 0


def quotient(var x: Int32) -> Int64:
    return 60 // Int64(x)


def main() raises:
    var values: List[Int16] = [99, 6, 0, 4, 3, 7]
    var offsets: List[Int32] = [1, 0, 2, 4]
    var left = Expression(indexed(Span(values))).slice(1, 6).map(as_unary(widen))
    var deltas = left^.zip_with(Expression(indexed(Span(offsets))), as_binary(difference))
    var query = deltas^.select(as_unary(positive), as_unary(quotient))
    var output = List[Int64](length=4, fill=-1)
    print(query.count())
    var written = query.compact(output)
    for i in range(written):
        print(output[i])
