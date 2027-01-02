# error: destination must match the projection
from fp.data import Result, Ok
from fp.numax import indexed
from numax.core.tensor import Static


def route(var x: Int32) -> Result[Int32, Int64]:
    return Ok(x)


def main() raises:
    var x = Static[.int32, 2]()
    var columns = (Static[.int32, 2](), Static[.int32, 2](), Static[.int32, 2]())
    indexed().map[route]().run_into(columns, x)
