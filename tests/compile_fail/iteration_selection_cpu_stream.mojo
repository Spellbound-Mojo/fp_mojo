# error: invalid call to '_cpu'
from fp.iteration._cpu_selection import _cpu
from fp.iteration._sources import _SpanCursor


def main():
    var data: List[Int32] = [1, 3]
    # Even a cursor with a contiguous suffix owns ordered progress.
    _ = _cpu(_SpanCursor(Span(data)))
