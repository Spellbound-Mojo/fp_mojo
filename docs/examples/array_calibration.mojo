from fp.arrays import Above, Execution, Executor, slot, stage


def boost(var value: Int32, var amount: Int32) -> Int32:
    return value + amount


def project[E: Execution](mut ex: E) raises:
    var job = slot().filter(Above(Int32(0))).map(stage[boost, name="scores.boost"](Int32(5)))
    for n in [128, 512]:
        var sample = List[Int32](length=n, fill=2)
        _ = ex.calibrate(job, sample)

    var xs = List[Int32](length=256, fill=2)
    var info = ex.explain(job, xs)
    print(info.estimate_source() == .interpolated)
    var result = ex.run(job, xs)
    print(len(result), result[0])


def main() raises:
    var ex = Executor()
    ex.tuning.interpolate = True
    project(ex)
