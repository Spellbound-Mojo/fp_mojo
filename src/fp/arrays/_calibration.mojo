"""Describe repeatable computations separately from the cost of one request."""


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


@fieldwise_init
struct _Workload(Copyable):
    var identity: _Identity
    var size: _Dimensions
    # Extra constraints for comparing different lengths. The exact-match
    # contract above predates interpolation and stays unchanged.
    var source: DType
    var stride: Int
    var resident: Bool
    var packed: Bool
    var hits: Optional[Int]

    def matches(self, other: Self) -> Bool:
        return self.size.matches(other.size) and self.identity.matches(other.identity)

    def compatible(self, other: Self) -> Bool:
        # Unknown density remains unknown. A proven output length can
        # share a curve with another full or empty selection only.
        if Bool(self.hits) != Bool(other.hits):
            return False
        if self.hits:
            var current = self.hits.value()
            var measured = other.hits.value()
            if not ((current == 0 and measured == 0)
                    or (current == self.size.length and measured == other.size.length)):
                return False
        return (
            self.stride > 0 and self.stride == other.stride and self.source == other.source
            and self.resident == other.resident and self.packed == other.packed
            and self.identity.matches(other.identity)
        )


@fieldwise_init
struct _Evidence(Copyable):
    var key: _Workload
    var recordable: Bool
    var interval: Optional[Tuple[Int, Int]]


struct _Bracket(Copyable):
    """Nearest compatible measurement on each side, independent of insertion order."""
    var lower: Optional[Int]
    var upper: Optional[Int]
    var start: Int
    var stop: Int

    def __init__(out self):
        self.lower = None
        self.upper = None
        self.start = 0
        self.stop = Int.max

    def consider(mut self, query: _Workload, sample: _Workload, index: Int):
        var n = sample.size.length
        if n <= self.start or n >= self.stop or not query.compatible(sample):
            return
        if n < query.size.length:
            self.start = n
            self.lower = index
        elif n > query.size.length:
            self.stop = n
            self.upper = index

    def weights(self, length: Int) -> Tuple[Float64, Float64]:
        debug_assert(self.start < length and length < self.stop)
        var fraction = Float64(length - self.start) / Float64(self.stop - self.start)
        # Interpolate completed execution totals, then divide by the new
        # length. The normalized weight avoids forming large endpoint totals.
        var execution = fraction * (Float64(self.stop) / Float64(length))
        return (fraction, min(execution, Float64(1)))


def _blend(a: Float64, b: Float64, t: Float64) -> Float64:
    return a + (b - a) * t
