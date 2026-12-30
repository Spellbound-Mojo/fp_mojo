from fp.arrays import Executor, slot


def above(var x: Int32, var limit: Int32) -> Bool:
    return x > limit


def main() raises:
    var ex = Executor()
    var xs: List[Int32] = [99, 1, 4, 7, 2]
    var limit = Int32(3)
    var job = slot().drop(1).filter[above](limit).count()
    print(ex.run(job, xs))
