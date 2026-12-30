from fp.arrays import Above, Count, Executor, slot


def difference(var actual: Int32, var expected: Int32) -> Int32:
    return actual - expected


def main() raises:
    var ex = Executor()
    var actual: List[Int32] = [10, 5, 7, 12]
    var expected: List[Int32] = [8, 6, 7]
    var deltas = slot[0]().zip_with[difference](slot[1]())
    var all_values = ex.run(deltas, actual, expected)
    print(len(all_values), all_values[1])
    var over = deltas^.filter(Above(Int32(0)))
    print(ex.run(over, Count(), actual, expected))
    var under = ex.run(over, expected, actual)
    print(under[0])
