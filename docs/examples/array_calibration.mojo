from fp.arrays import Above, Compact, Execution, Executor, add, slot


def project[E: Execution](mut ex: E) raises:
    var job = slot[0]().filter(Above(Int32(0))).map(add(Int32(5)))
    for n in [128, 512]:
        var sample = List[Int32](length=n, fill=2)
        _ = ex.calibrate(job, Compact(), sample)

    var xs = List[Int32](length=256, fill=2)
    var info = ex.explain(job, Compact(), xs)
    print(info.estimate_source() == .interpolated)
    var result = ex.run(job, Compact(), xs)
    print(len(result), result[0])


def main() raises:
    var ex = Executor()
    ex.tuning.interpolate = True
    project(ex)
