"""Reusable, stream-local MAX staging owned by the synchronous executor."""

from max.gpu.host import DeviceBuffer, DeviceContext, HostBuffer
from std.sys.info import size_of
from std.memory import unsafe_memcpy


@fieldwise_init
struct _Pair(Movable):
    var host: HostBuffer[.uint8]
    var device: DeviceBuffer[.uint8]


@fieldwise_init
struct _Buffers(Movable):
    var ctx: DeviceContext[]
    var slots: List[_Pair]
    var pending: Bool
    var chaining: Bool
    var uploads: List[_Pair]
    var queued: List[DeviceBuffer[.uint8]]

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
            self.pending = False
            self.chaining = False
            self.queued.clear()
            self.uploads.clear()

    def _reserve(mut self, i: Int, count: Int) raises:
        # Only the owner grows this list, once per distinct operand per
        # submission. All previous uses must have completed before entry.
        self.pending = True
        if i < len(self.slots) and len(self.slots[i].device) >= count:
            return
        var buffers = _Pair(self.ctx.enqueue_create_host_buffer[.uint8](max(1, count)),
                            self.ctx.enqueue_create_buffer[.uint8](max(1, count)))
        if i == len(self.slots):
            self.slots.append(buffers^)
        else:
            self.slots[i] = buffers^

    def device[dtype: DType](mut self, i: Int, n: Int) raises -> DeviceBuffer[dtype]:
        self._reserve(i, n * size_of[Scalar[dtype]]())
        return self.slots[i].device.create_sub_buffer[dtype](0, n)

    def upload[dtype: DType, o: ImmOrigin](
        mut self, i: Int, xs: Span[Scalar[dtype], o],
    ) raises -> DeviceBuffer[dtype]:
        var n = len(xs)
        var buffer = self.device[dtype](i, n)
        var host = self.slots[i].host.create_sub_buffer[dtype](0, n)
        # Both spans contain exactly n initialized scalar slots and are
        # disjoint. The executor keeps pinned storage alive through finish.
        unsafe_memcpy(dest=host.as_span().unsafe_ptr(), src=xs.unsafe_ptr(), count=n)
        self.ctx.enqueue_copy(buffer, host)
        return buffer^

    def download[dtype: DType, o: MutOrigin](
        mut self, i: Int, buffer: DeviceBuffer[dtype], output: Span[Scalar[dtype], o],
    ) raises:
        var n = len(output)
        var host = self.slots[i].host.create_sub_buffer[dtype](0, n)
        self.pending = True
        self.ctx.enqueue_copy(host, buffer)
        self.finish()
        unsafe_memcpy(dest=output.unsafe_ptr(), src=host.as_span().unsafe_ptr(), count=n)

    def read[dtype: DType](
        mut self, i: Int, device: DeviceBuffer[dtype],
    ) raises -> List[Scalar[dtype]]:
        var out = List[Scalar[dtype]](length=len(device), fill=0)
        self.download(i, device, Span(out))
        return out^
