# error: column dtypes must match the logical value
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    var wrong_tag = Static[.int64, 3]()
    var payload = Static[.int32, 3]()
    _ = indexed().columns[Optional[Int32]]().run(wrong_tag, payload)
