# error: selection requires matching non-raising stages
from fp.arrays import Above, Executor, indexed
from fp.functions import as_unary


def fail(var arg: Int32) raises Int32 -> Int32:
    raise arg


def main() raises:
    var xs: List[Int32] = [1]
    var ex = Executor()
    var job = indexed().filter(Above(Int32(0))).map(as_unary(fail)).count()
    _ = ex.run(job, xs)
