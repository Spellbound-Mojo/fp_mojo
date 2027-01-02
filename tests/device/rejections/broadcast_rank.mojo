# error: broadcast shape must match the retained axes
from fp.numax import indexed
from numax.core.tensor import Static


def subtract(var x: Int32, var y: Int32) -> Int32:
    return x - y


def main() raises:
    var job = indexed().zip_with[subtract](indexed[1]().broadcast(axis=1))
    _ = job.run(Static[.int32, 2, 2](), Static[.int32, 1, 1, 2]())
