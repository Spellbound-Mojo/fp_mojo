from fp.arrays import Above, Count, Executor, indexed


def difference(var actual: Int32, var expected: Int32) -> Int32:
    return actual - expected


def main() raises:
    var ex = Executor()
    var actual: List[Int32] = [10, 5, 7, 12]
    var expected: List[Int32] = [8, 6, 7]
    var deltas = indexed().zip_with[difference](indexed[1]())
    var all_values = deltas.run(actual, expected)
    print(len(all_values), all_values[1])
    var over = deltas^.filter(Above(Int32(0)))
    print(ex.run(over, Count(), actual, expected))
    var under = over.run(expected, actual)
    print(under[0])
