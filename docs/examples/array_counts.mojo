from fp.arrays import indexed


def above(var x: Int32, var limit: Int32) -> Bool:
    return x > limit


def main() raises:
    var xs: List[Int32] = [99, 1, 4, 7, 2]
    var limit = Int32(3)
    var job = indexed().drop(1).filter[above](limit).count()
    print(job.run(xs))
