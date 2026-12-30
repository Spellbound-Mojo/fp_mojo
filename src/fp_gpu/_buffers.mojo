"""Stream-local storage for queued results and explicit transfers."""

from max.gpu.host import DeviceBuffer, DeviceContext, HostBuffer
from std.sys.info import size_of
from std.memory import unsafe_memcpy


@fieldwise_init
struct _Traffic(Copyable):
    var pinned: Int
    var allocations: Int
    var uploaded: Int
    var downloaded: Int
    var waits: Int


struct _Buffers(Movable):
    var ctx: DeviceContext[]
    var download: Optional[HostBuffer[.uint8]]
    var pending: Bool
    var chaining: Bool
    var uploads: List[HostBuffer[.uint8]]
    var queued: List[DeviceBuffer[.uint8]]

    var traffic: _Traffic

    def __init__(out self, ctx: DeviceContext[]):
        self.ctx = ctx.copy()
        self.download = None
        self.pending = False
        self.chaining = False
        self.uploads = List[HostBuffer[.uint8]]()
        self.queued = List[DeviceBuffer[.uint8]]()
        self.traffic = _Traffic(0, 0, 0, 0, 0)

    def snapshot[dtype: DType, o: ImmOrigin](mut self, xs: Span[Scalar[dtype], o]) raises -> DeviceBuffer[dtype]:
        # Upload storage escapes as a native handle. Retain its pinned
        # snapshot and device allocation before enqueueing the copy.
        var n = len(xs)
        var size = n * size_of[Scalar[dtype]]()
        var output = self.allocate[dtype](n)
        self.uploads.append(self.ctx.enqueue_create_host_buffer[.uint8](max(1, size)))
        self.traffic.pinned += 1
        var host = self.uploads[len(self.uploads) - 1].create_sub_buffer[dtype](0, n)
        unsafe_memcpy(dest=host.as_span().unsafe_ptr(), src=xs.unsafe_ptr(), count=n)
        self.ctx.enqueue_copy(output, host)
        self.traffic.uploaded += size
        return output^

    def keep[dtype: DType](mut self, buf: DeviceBuffer[dtype]) raises:
        # MAX sub-buffers share ownership. Retain each result even if the
        # user immediately consumes or drops its handle, including on error.
        self.queued.append(buf.create_sub_buffer[.uint8](0, len(buf) * size_of[Scalar[dtype]]()))

    def allocate[d: DType](mut self, n: Int) raises -> DeviceBuffer[d]:
        var output = self.ctx.enqueue_create_buffer[d](n)
        self.keep(output)
        self.traffic.allocations += 1
        return output^

    def finish(mut self) raises:
        if self.pending:
            self.ctx.synchronize()
            self.traffic.waits += 1
            self.pending = False
            self.chaining = False
            self.queued.clear()
            self.uploads.clear()

    def _completed[d: DType](mut self, device: DeviceBuffer[d]) raises -> HostBuffer[d]:
        # Reads finish individually. Even a compact prefix can reuse the
        # same pinned allocation after the count has been consumed.
        self.pending = True
        var size = len(device) * size_of[Scalar[d]]()
        if not self.download or len(self.download.value()) < size:
            self.download = self.ctx.enqueue_create_host_buffer[.uint8](max(1, size))
            self.traffic.pinned += 1
        var host = self.download.value().create_sub_buffer[d](0, len(device))
        self.ctx.enqueue_copy(host, device)
        self.traffic.downloaded += size
        self.finish()
        return host^

    @staticmethod
    def _copy_into[d: DType, o: MutOrigin](host: HostBuffer[d], output: Span[Scalar[d], o]):
        # The stream has completed. The caller supplied disjoint storage
        # and the terminal validated capacity before this transfer.
        debug_assert(len(output) >= len(host))
        unsafe_memcpy(dest=output.unsafe_ptr(), src=host.as_span().unsafe_ptr(), count=len(host))

    def read_into[d: DType, o: MutOrigin](
        mut self, device: DeviceBuffer[d], output: Span[Scalar[d], o],
    ) raises:
        Self._copy_into(self._completed(device), output)

    def read[d: DType](mut self, device: DeviceBuffer[d]) raises -> List[Scalar[d]]:
        var result = List[Scalar[d]](length=len(device), fill=0)
        self.read_into(device, Span(result))
        return result^

    def scalar[d: DType](mut self, device: DeviceBuffer[d]) raises -> Scalar[d]:
        # A queued count occupies exactly one word.
        # Copy it before the next submission can reuse the pinned slot.
        debug_assert(len(device) == 1)
        var host = self._completed(device)
        return host.as_span()[0]
