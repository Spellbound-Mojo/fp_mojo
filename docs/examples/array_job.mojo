from fp.arrays import Above, Compact, Execution, Executor, add, slot


def project[E: Execution](mut ex: E, xs: List[Int32]) raises:
    var job = slot[0]().filter(Above(Int32(0))).map(add(Int32(5)))
    var info = ex.explain(job, Compact(), xs)
    var values = ex.run(job, Compact(), xs)
    print(info.length, len(values))
    for value in values:
        print(value)


def main() raises:
    var ex = Executor()
    var xs: List[Int32] = [-1, 3, 0, 7]
    project(ex, xs)
