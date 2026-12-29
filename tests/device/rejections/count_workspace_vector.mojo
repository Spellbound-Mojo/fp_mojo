# error: count workspace has no vector output
from max.gpu.host import DeviceContext
from fp_gpu import CountWorkspace


def main() raises:
    var ctx = DeviceContext()
    var work = CountWorkspace[.int16].allocate(ctx, 2)
    work.output().enqueue_fill(0)
