"""Choose among legal executions before binding any execution resource."""


enum _Backend:
    case unavailable
    case scalar
    case simd
    case device


enum _Reason:
    case unavailable
    case override
    case capability
    case estimates
    case residence


@fieldwise_init
struct _Decision(Copyable):
    var backend: _Backend
    var reason: _Reason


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
        return self.decide(
            prefer_packs, uses=uses, cpu_cost=cpu_cost, device_cost=device_cost
        ).backend

    @inline(.always)
    def decide(
        self, prefer_packs: Bool = False, *, uses: Int = 1,
        cpu_cost: Optional[_Cost] = None, device_cost: Optional[_Cost] = None,
        force: Optional[_Backend] = None,
    ) -> _Decision:
        debug_assert(uses > 0)
        if force:
            var target = force.value()
            if ((target == .device and self.device) or (target == .simd and self.simd)
                or (target == .scalar and self.scalar)):
                return _Decision(target, .override)
            return _Decision(.unavailable, .unavailable)
        if not self.scalar:
            if self.device:
                return _Decision(.device, .capability)
            return _Decision(.unavailable, .unavailable)
        var cpu = _Backend.simd if self.simd and prefer_packs else _Backend.scalar
        if not self.device:
            return _Decision(cpu, .capability)
        if Bool(cpu_cost) and Bool(device_cost):
            var host = cpu_cost.value().total(uses)
            var gpu = device_cost.value().total(uses)
            if host < gpu:
                return _Decision(cpu, .estimates)
            if gpu < host:
                return _Decision(.device, .estimates)
        return _Decision(_Backend.device if self.resident else cpu, .residence)
