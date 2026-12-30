# error: no matching method in call to 'read'
from max.gpu.host import DeviceContext
from fp_gpu import CompactWorkspace, Executor


def main() raises:
    var ctx = DeviceContext()
    var ex = Executor(ctx)
    var work = CompactWorkspace[.int32].allocate(ctx, 4)
    _ = ex.read(work)
