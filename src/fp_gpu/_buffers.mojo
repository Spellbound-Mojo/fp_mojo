"""Reusable, stream-local MAX staging owned by the synchronous executor."""

from max.gpu.host import DeviceBuffer, DeviceContext, HostBuffer
from std.sys.info import size_of
from std.memory import unsafe_memcpy
from fp.arrays._staging import _Stager


@fieldwise_init
struct _Pair(Movable):
    var host: Optional[HostBuffer[.uint8]]
    var device: Optional[DeviceBuffer[.uint8]]


@fieldwise_init
struct _Traffic(Copyable):
    var pinned: Int
    var allocations: Int
    var uploaded: Int
    var downloaded: Int
    var waits: Int


struct _Buffers(Movable, _Stager):
    comptime Buffer[dtype: DType] = DeviceBuffer[dtype]
    var ctx: DeviceContext[]
    var slots: List[_Pair]
    var pending: Bool
    var chaining: Bool
    var uploads: List[_Pair]
    var queued: List[DeviceBuffer[.uint8]]

    var traffic: _Traffic

    def __init__(out self, ctx: DeviceContext[]):
        self.ctx = ctx.copy()
        self.slots = List[_Pair]()
        self.pending = False
        self.chaining = False
        self.uploads = List[_Pair]()
        self.queued = List[DeviceBuffer[.uint8]]()
        self.traffic = _Traffic(0, 0, 0, 0, 0)

    def snapshot[dtype: DType, o: ImmOrigin](mut self, xs: Span[Scalar[dtype], o]) raises -> DeviceBuffer[dtype]:
        var input = self.upload(len(self.slots), xs)
        # This pair escapes the staging pool. A later run must never
        # overwrite a buffer kept by the caller after synchronization.
        self.uploads.append(self.slots.pop())
        return input^

    def keep[dtype: DType](mut self, buf: DeviceBuffer[dtype]) raises:
        # MAX sub-buffers share ownership. Retain each result even if the
        # user immediately consumes or drops its handle, including on error.
        self.queued.append(buf.create_sub_buffer[.uint8](0, len(buf) * size_of[Scalar[dtype]]()))

    def _ready(self) raises:
        if self.pending:
            raise Error("finish outstanding device work before reusing storage")

    def finish(mut self) raises:
        if self.pending:
            self.ctx.synchronize()
            self.traffic.waits += 1
            self.pending = False
            self.chaining = False
            self.queued.clear()
            self.uploads.clear()

    def _reserve[d: DType](mut self, i: Int, n: Int) -> Int:
        # Grow pinned and device capacity independently. Replacing one
        # side must not discard the other when the terminal changes.
        self.pending = True
        if i == len(self.slots):
            self.slots.append(_Pair(None, None))
        return max(1, n * size_of[Scalar[d]]())

    # Native pinned and device handles have distinct allocation methods
    # and lifetimes. Only the byte capacity and slot policy are shared.

    def _host[d: DType](mut self, i: Int, n: Int) raises -> HostBuffer[d]:
        # A scratch slot never needs pinned memory. A compact result
        # allocates only enough host space for the live prefix.
        var size = self._reserve[d](i, n)
        ref slot = self.slots[i]
        if not slot.host or len(slot.host.value()) < size:
            slot.host = self.ctx.enqueue_create_host_buffer[.uint8](size)
            self.traffic.pinned += 1
        return slot.host.value().create_sub_buffer[d](0, n)

    def device[dtype: DType](mut self, i: Int, n: Int) raises -> DeviceBuffer[dtype]:
        var size = self._reserve[dtype](i, n)
        ref slot = self.slots[i]
        if not slot.device or len(slot.device.value()) < size:
            slot.device = self.ctx.enqueue_create_buffer[.uint8](size)
            self.traffic.allocations += 1
        return slot.device.value().create_sub_buffer[dtype](0, n)

    def upload[dtype: DType, o: ImmOrigin](
        mut self, i: Int, xs: Span[Scalar[dtype], o],
    ) raises -> DeviceBuffer[dtype]:
        var n = len(xs)
        var buffer = self.device[dtype](i, n)
        var host = self._host[dtype](i, n)
        # Both spans contain exactly n initialized scalar slots and are
        # disjoint. The executor keeps pinned storage alive through finish.
        unsafe_memcpy(dest=host.as_span().unsafe_ptr(), src=xs.unsafe_ptr(), count=n)
        self.ctx.enqueue_copy(buffer, host)
        self.traffic.uploaded += n * size_of[Scalar[dtype]]()
        return buffer^

    def _queue[d: DType](mut self, i: Int, device: DeviceBuffer[d]) raises -> HostBuffer[d]:
        var host = self._host[d](i, len(device))
        self.ctx.enqueue_copy(host, device)
        self.traffic.downloaded += len(device) * size_of[Scalar[d]]()
        return host^

    @staticmethod
    def _copy_into[d: DType, o: MutOrigin](host: HostBuffer[d], output: Span[Scalar[d], o]):
        # The stream has completed. The caller supplied disjoint storage
        # and the terminal validated capacity before this transfer.
        debug_assert(len(output) >= len(host))
        unsafe_memcpy(dest=output.unsafe_ptr(), src=host.as_span().unsafe_ptr(), count=len(host))

    @staticmethod
    def _collect[d: DType](host: HostBuffer[d]) -> List[Scalar[d]]:
        var result = List[Scalar[d]](length=len(host), fill=0)
        Self._copy_into(host, Span(result))
        return result^

    def _completed[d: DType](mut self, i: Int, device: DeviceBuffer[d]) raises -> HostBuffer[d]:
        var host = self._queue(i, device)
        self.finish()
        return host^

    def read_into[d: DType, o: MutOrigin](
        mut self, i: Int, device: DeviceBuffer[d], output: Span[Scalar[d], o],
    ) raises:
        Self._copy_into(self._completed(i, device), output)

    def read[d: DType](mut self, i: Int, device: DeviceBuffer[d]) raises -> List[Scalar[d]]:
        return Self._collect(self._completed(i, device))

    def scalar[d: DType](mut self, i: Int, device: DeviceBuffer[d]) raises -> Scalar[d]:
        # The count and reduction contracts each supply exactly one word.
        # Copy it before the next submission can reuse the pinned slot.
        debug_assert(len(device) == 1)
        var host = self._completed(i, device)
        return host.as_span()[0]

    def read_pair[d: DType, e: DType](
        mut self, i: Int, first: DeviceBuffer[d], second: DeviceBuffer[e],
    ) raises -> Tuple[List[Scalar[d]], List[Scalar[e]]]:
        var a = self._queue(i, first)
        var b = self._queue(i+1, second)
        self.finish()
        return (Self._collect(a), Self._collect(b))

    def stage[dtype: DType, o: ImmOrigin, M: Movable & Deinitable](
        mut self, i: Int, xs: Span[Scalar[dtype], o], mirror: Optional[M],
    ) raises -> Self.Buffer[dtype]:
        comptime if M != type_of(None):
            comptime assert M == DeviceBuffer[dtype]
            if mirror:
                return rebind[DeviceBuffer[dtype]](mirror.value()).copy()
        return self.upload(i, xs)
