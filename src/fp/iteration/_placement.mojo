"""Resolve the requested CPU traversal against the actual view."""


enum _Backend:
    case unavailable
    case scalar
    case simd


enum _Exclusion:
    case eligible
    case layout
    case known


enum _Reason:
    case unavailable
    case override
    case capability


struct _Decision(Copyable):
    var backend: _Backend
    var reason: _Reason

    def __init__(out self, packs: Bool, prefer: Bool, force: Optional[_Backend]):
        if force:
            var target = force.value()
            if target == .scalar or (target == .simd and packs):
                self.backend = target
                self.reason = .override
            else:
                self.backend = .unavailable
                self.reason = .unavailable
        else:
            self.backend = _Backend.simd if packs and prefer else _Backend.scalar
            self.reason = .capability
