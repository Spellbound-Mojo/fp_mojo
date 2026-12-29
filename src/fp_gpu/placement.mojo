"""Synchronous placement for a dense job with caller-owned transfer buffers."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext, HostBuffer
from std.math import isfinite
from std.sys.info import size_of
from std.builtin.rebind import downcast
from fp.arrays._expression import Expression
from fp.arrays._terminals import Dense
from fp.arrays.indexed import Indexed, indexed
from fp.iteration._sources import _IndexedView
from _fp_gpu._binding import _DeviceBinding
from fp.arrays._plan import Plan, _Node
from fp.arrays.terminals import _dense
from fp.iteration._placement import _Backend, _Cost, _Decision, _Placement
from fp.iteration._pack_policy import _prefer_packs
from fp.iteration._packs import _pack_width, _can_pack
from ._expression import TensorExpr, tensor
from .terminals import enqueue


@fieldwise_init
struct DenseCosts(Copyable):
    """Measured costs in one time unit. Execution rates are per result.

    Movement rates are per byte. Submission and completion are fixed costs
    for this operation, including the fixed overhead of any transfers.
    """
    var scalar: Float64
    var simd: Float64
    var device: Float64
    var upload: Float64
    var download: Float64
    var submit: Float64
    var wait: Float64

    def _validate(self) raises:
        var fields = (self.scalar, self.simd, self.device, self.upload, self.download, self.submit, self.wait)
        comptime for i in range(7):
            var x = fields[i]
            if x < 0 or not isfinite(x):
                raise Error("expected finite nonnegative costs")


def execute[N: _Node, dtype: DType, result: DType](
    ctx: DeviceContext, job: Plan[N], request: Dense,
    source: HostBuffer[dtype], mut output: HostBuffer[result],
    mut staged: DeviceBuffer[dtype], mut destination: DeviceBuffer[result],
    *, allow_transfer: Bool = False, allow_wait: Bool = False, resident: Bool = False,
    costs: Optional[DenseCosts] = None, force: Optional[_Backend] = None,
) raises -> _Decision:
    """Execute a portable single-input job and return the placement decision.

    Supply disjoint caller-owned buffers. The host input must be current.
    Set resident only if staged already holds its identical contents.
    Both transfers and a wait must be authorized for a device result.
    Device buffers must match the respective host lengths for whole copies.
    Keep all buffers alive and unchanged after a submission error until the
    stream is known to be quiescent. No failed submission is replayed.
    """
    var host = job.bind(indexed(source.as_span()))
    var n = len(host)
    if len(output) != n:
        raise Error("automatic execution needs exactly one slot per result")
    # Mojo cannot refine a variadic plan's associated binding from
    # the input alone. Check its exact native type before accessing it.
    comptime V = downcast[type_of(host).B._Source, _IndexedView]
    comptime assert type_of(host).B == Indexed[V]
    ref local_job = rebind[Expression[Indexed[V]]](host)
    ref view = local_job._binding._view
    comptime assert V.Element == Scalar[result]
    comptime w = _pack_width[V, result]()
    var options = _Placement(
        device_input=False, device_output=False, queued=False, host=True,
        packs=w > 1 and n >= w and _can_pack(view),
        accelerator=ctx.api() != "cpu" and n > 0 and len(staged) == len(source)
            and len(destination) == n and len(source) <= Int(Int32.max),
        allow_transfer=allow_transfer, allow_wait=allow_wait,
    )
    var prefer = _prefer_packs[result, w](n)
    var cpu = Optional[_Cost]()
    var gpu = Optional[_Cost]()
    if costs:
        ref rate = costs.value()
        rate._validate()
        prefer = rate.simd < rate.scalar
        var local = rate.simd if options.simd and prefer else rate.scalar
        cpu = _Cost(0, 0, Float64(n) * local, 0, 0)
        gpu = _Cost(
            0.0 if resident else rate.upload * Float64(len(source)) * Float64(size_of[Scalar[dtype]]()),
            rate.submit, rate.device * Float64(n), rate.wait,
            rate.download * Float64(n) * Float64(size_of[Scalar[result]]()),
        )
    var decision = options.decide(prefer, cpu_cost=cpu, device_cost=gpu, force=force)
    if decision.backend == .unavailable:
        raise Error("requested execution is unavailable")
    if decision.backend == .device:
        var src = TileTensor(staged, row_major(len(source))).as_imm()
        var root = tensor(src)
        comptime Bound = N.Bound[type_of(root)]
        comptime B = downcast[Bound._Source, _DeviceBinding]
        comptime assert Bound == TensorExpr[B]
        var candidate = Optional[Expression[Bound]]()
        try:
            candidate = job.bind(root)
        except e:
            # Only binding can reject a narrower device index range here.
            # Keep every queue operation outside this recovery boundary.
            if force:
                raise e^
            options.device = False
            decision = options.decide(prefer)
        if candidate:
            ref bound = rebind[Expression[TensorExpr[B]]](candidate.value())
            if not resident:
                ctx.enqueue_copy(staged, source)
            enqueue(ctx, bound, request, TileTensor(destination, row_major(n)))
            ctx.enqueue_copy(output, destination)
            ctx.synchronize()
            return decision^
    var out = output.as_span()
    _dense(local_job, rebind[Span[V.Element, type_of(out).origin]](out), decision.backend)
    return decision^
