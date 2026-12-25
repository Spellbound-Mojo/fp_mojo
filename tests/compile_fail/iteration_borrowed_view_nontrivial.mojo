# error: violated constraint
# error: __unsafe_is_trivially_copyable
# error: __unsafe_is_trivially_deinitable
from fp.iteration._sources import _SpanView


def main():
    var data: List[String] = ["owned"]
    _ = _SpanView(data)
