"""Choose among legal executions before binding any execution resource."""


enum _Backend:
    case unavailable
    case scalar
    case simd
    case device


enum _Exclusion:
    """First failed prerequisite for one implementation."""
    case eligible
    case layout
    case empty
    case context
    case storage
    case index_range
    case transfer
    case wait
    case residency
    case known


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


struct _Estimates(Copyable):
    """Completed costs shared by the decision and its explanation."""
    var prefer_packs: Bool
    var scalar: Optional[Float64]
    var simd: Optional[Float64]
    var device: Optional[Float64]

    def __init__(out self, prefer_packs: Bool):
        self.prefer_packs = prefer_packs
        self.scalar = None
        self.simd = None
        self.device = None

    def price(mut self, items: Int, scalar: Float64, simd: Float64, device: _Cost):
        # Compare unit rates before scaling. Rounded totals can tie.
        self.prefer_packs = simd < scalar
        self.scalar = scalar * Float64(items)
        self.simd = simd * Float64(items)
        self.device = device.total(1)


struct _Placement(Copyable):
    """Intersect capabilities, input and result residence and completion.

    Availability includes the operation's typed permissions and any scratch
    constraints. Estimates can only choose between surviving candidates.
    """
    var scalar: Bool
    var simd: Bool
    var device: Bool
    var resident: Bool
    var device_exclusion: _Exclusion

    @inline(.always)
    def __init__(
        out self, *, device_input: Bool, device_output: Bool, queued: Bool,
        host: Bool, packs: Bool, accelerator: Bool,
        allow_transfer: Bool = False, allow_wait: Bool = False,
        empty: Bool = False, encodable: Bool = True, storage: Bool = True, indexable: Bool = True,
    ):
        self.resident = device_input
        self.scalar = host and not queued and (
            allow_transfer or (not device_input and not device_output)
        )
        self.simd = self.scalar and packs
        # Report the same first failed condition that excludes the device.
        self.device_exclusion = .eligible
        if empty:
            self.device_exclusion = .empty
        elif not accelerator:
            self.device_exclusion = .context
        elif not encodable:
            self.device_exclusion = .layout
        elif not storage:
            self.device_exclusion = .storage
        elif not indexable:
            self.device_exclusion = .index_range
        elif not allow_transfer and not (device_input and device_output):
            self.device_exclusion = .transfer
        elif not queued and not allow_wait:
            self.device_exclusion = .wait
        self.device = self.device_exclusion == .eligible

    @inline(.always)
    def choose(
        self, prefer_packs: Bool = False, *, uses: Int = 1,
        cpu_cost: Optional[_Cost] = None, device_cost: Optional[_Cost] = None,
    ) -> _Backend:
        debug_assert(uses > 0)
        var estimates = _Estimates(prefer_packs)
        if cpu_cost:
            # The caller has already priced its preferred CPU traversal.
            estimates.scalar = cpu_cost.value().total(uses)
            estimates.simd = estimates.scalar.copy()
        if device_cost:
            estimates.device = device_cost.value().total(uses)
        return self.decide(estimates).backend

    @inline(.always)
    def decide(
        self, estimates: _Estimates, *, force: Optional[_Backend] = None,
    ) -> _Decision:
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
        var packed = self.simd and estimates.prefer_packs
        var cpu = _Backend.simd if packed else _Backend.scalar
        if not self.device:
            return _Decision(cpu, .capability)
        if Bool(estimates.scalar) and Bool(estimates.device):
            var host = estimates.simd.value() if packed else estimates.scalar.value()
            var gpu = estimates.device.value()
            if host < gpu:
                return _Decision(cpu, .estimates)
            if gpu < host:
                return _Decision(.device, .estimates)
        return _Decision(_Backend.device if self.resident else cpu, .residence)
