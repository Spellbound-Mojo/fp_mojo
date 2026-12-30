"""Describe repeatable computations separately from the cost of one request."""


enum _Coverage:
    case supplied
    case host
    case device


enum _EstimateSource:
    case absent
    case supplied
    case exact
    case interpolated


@fieldwise_init
struct _Identity(Copyable):
    # Type names and operation symbols are local to the current executable.
    var target: String
    var plan: StaticString
    var action: StaticString
    var symbols: String
    var dtype: DType
    var contiguous: Bool

    def matches(self, other: Self) -> Bool:
        return (
            self.contiguous == other.contiguous and self.dtype == other.dtype
            and self.symbols == other.symbols and self.target == other.target
            and self.plan == other.plan and self.action == other.action
        )


@fieldwise_init
struct _Dimensions(Copyable):
    var length: Int
    var upload: Int
    var download: Int
    var scratch: Int

    def matches(self, other: Self) -> Bool:
        return (
            self.length == other.length and self.upload == other.upload
            and self.download == other.download and self.scratch == other.scratch
        )


# In slot order, then in plan order for repeated uses. The type of the
# plan fixes which slot each leaf refers to. No storage address is retained.
comptime _Access = Tuple[DType, Bool, Int, Int]


struct _Accesses(Copyable):
    """Keep the first input inline. A zip retains the other affine uses."""
    var first: Optional[_Access]
    var others: List[_Access]

    def __init__(out self):
        self.first = None
        self.others = List[_Access]()

    def record(mut self, dtype: DType, resident: Bool, start: Int, step: Int):
        var item = (dtype, resident, start, step)
        if self.first:
            self.others.append(item^)
        else:
            self.first = item^

    def matches(self, other: Self) -> Bool:
        return self.first == other.first and self.others == other.others


@fieldwise_init
struct _Workload(Copyable):
    var identity: _Identity
    var size: _Dimensions
    var inputs: _Accesses
    var scalable: Bool
    var packed: Bool
    var hits: Optional[Int]

    def compatible(self, other: Self) -> Bool:
        # Multi-row and degenerate jobs have no length curve.
        if not self.scalable and not self.size.matches(other.size):
            return False
        # Unknown density remains unknown. A proven output length can
        # share a curve with another full or empty selection only.
        if Bool(self.hits) != Bool(other.hits):
            return False
        if self.hits:
            var current = self.hits.value()
            var measured = other.hits.value()
            if not ((self.size.length == other.size.length and current == measured)
                    or (current == 0 and measured == 0)
                    or (current == self.size.length and measured == other.size.length)):
                return False
        return (
            self.scalable == other.scalable and self.packed == other.packed
            and self.inputs.matches(other.inputs)
            and self.identity.matches(other.identity)
        )


@fieldwise_init
struct _Evidence(Copyable):
    var key: _Workload
    var recordable: Bool
    var coverage: _Coverage
    var interval: Optional[Tuple[Int, Int]]


@fieldwise_init
struct _Bracket(Copyable):
    var start: Int
    var stop: Int

    def weights(self, length: Int) -> Tuple[Float64, Float64]:
        debug_assert(self.start < length and length < self.stop)
        var fraction = Float64(length - self.start) / Float64(self.stop - self.start)
        # Interpolate completed execution totals, then divide by the new
        # length. The normalized weight avoids forming large endpoint totals.
        var execution = fraction * (Float64(self.stop) / Float64(length))
        return (fraction, min(execution, Float64(1)))


def _blend(a: Float64, b: Float64, t: Float64) -> Float64:
    return a + (b - a) * t
