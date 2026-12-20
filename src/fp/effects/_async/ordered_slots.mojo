"""Owner-only iteration over reusable slots with stable integer handles."""


@fieldwise_init
struct _Links(Copyable):
    var previous: Int
    var next: Int


struct _OrderedSlots[restore: Bool](Movable):
    """Link occupied indices in physical order (restore) or allocation order.

    The payload remains in its owner's table. Only that owner changes links.
    Releasing a slot requires retiring its old handle first, by generation
    change in the poller or by consuming the unique child announcement.
    """
    var head: Int
    var _tail: Int
    var _links: List[_Links]
    var _free: List[Int]

    def __init__(out self):
        self.head = -1
        self._tail = -1
        self._links = List[_Links]()
        self._free = List[Int]()

    def next(self, index: Int) -> Int:
        return self._links[index].next

    def acquire(mut self) -> Int:
        var index = len(self._links)
        if len(self._free):
            index = self._free.pop()
            # LIFO reuse undoes removals in reverse order. In physical
            # order both saved neighbours are therefore live again.
            comptime if not Self.restore:
                self._links[index] = _Links(self._tail, -1)
        else:
            self._links.append(_Links(self._tail, -1))
        var before = self._links[index].previous
        var after = self._links[index].next
        if before < 0:
            self.head = index
        else:
            self._links[before].next = index
        if after < 0:
            self._tail = index
        else:
            self._links[after].previous = index
        return index

    def release(mut self, index: Int):
        var before = self._links[index].previous
        var after = self._links[index].next
        if before < 0:
            self.head = after
        else:
            self._links[before].next = after
        if after < 0:
            self._tail = before
        else:
            self._links[after].previous = before
        self._free.append(index)
