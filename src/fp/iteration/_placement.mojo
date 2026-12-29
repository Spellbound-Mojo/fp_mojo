"""Choose among legal executions before binding any execution resource."""


enum _Backend:
    case unavailable
    case scalar
    case simd
    case device


@fieldwise_init
struct _Cost(Copyable):
    """Comparable estimates in the same units through the requested result.

    Charge input and result movement once. Per-use work includes any
    submission and reflects the chosen reuse plan. Charge completion once.
    """
    var input: Float64
    var submit: Float64
    var execute: Float64
    var finish: Float64
    var output: Float64

    @inline(.always)
    def total(self, uses: Int) -> Float64:
        return self.input + Float64(uses) * (self.submit + self.execute) + self.finish + self.output


struct _Placement(Copyable):
    """Intersect capabilities, input and result residence and completion.

    Availability includes the operation's typed permissions and any scratch
    constraints. Estimates can only choose between surviving candidates.
    """
    var scalar: Bool
    var simd: Bool
    var device: Bool
    var resident: Bool

    @inline(.always)
    def __init__(
        out self, *, device_input: Bool, device_output: Bool, queued: Bool,
        host: Bool, packs: Bool, accelerator: Bool,
        allow_transfer: Bool = False, allow_wait: Bool = False,
    ):
        self.resident = device_input
        self.scalar = host and not queued and (
            allow_transfer or (not device_input and not device_output)
        )
        self.simd = self.scalar and packs
        self.device = accelerator and (queued or allow_wait) and (
            allow_transfer or (device_input and device_output)
        )

    @inline(.always)
    def choose(
        self, prefer_packs: Bool = False, *, uses: Int = 1,
        cpu_cost: Optional[_Cost] = None, device_cost: Optional[_Cost] = None,
    ) -> _Backend:
        debug_assert(uses > 0)
        if not self.scalar:
            return _Backend.device if self.device else _Backend.unavailable
        var cpu = _Backend.simd if self.simd and prefer_packs else _Backend.scalar
        if not self.device:
            return cpu
        if Bool(cpu_cost) and Bool(device_cost):
            var host = cpu_cost.value().total(uses)
            var gpu = device_cost.value().total(uses)
            if host < gpu:
                return cpu
            if gpu < host:
                return .device
        return _Backend.device if self.resident else cpu
