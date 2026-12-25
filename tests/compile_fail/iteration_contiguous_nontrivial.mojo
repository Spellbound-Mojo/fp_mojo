# error: @10 no matching function in initialization
# error: violated constraint
# error: __unsafe_is_trivially_copyable
# error: __unsafe_is_trivially_deinitable
from fp.iteration._contiguous import _SpanCursor


def main():
    var items: List[String] = ["owned"]
    _ = _SpanCursor(items)
