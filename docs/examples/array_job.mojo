from fp.arrays import Above, add, slot


def main() raises:
    var job = slot().filter(Above(Int32(0))).map(add(Int32(5)))
    var xs: List[Int32] = [-1, 3, 0, 7]
    var values = job.run(xs)
    print(len(xs), len(values))
    for value in values:
        print(value)
