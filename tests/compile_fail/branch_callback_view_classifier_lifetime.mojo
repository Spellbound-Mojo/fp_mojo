# error: use of uninitialized value 'classifier'
from fp.functions import partial
from fp.iteration import partition_map, Unbounded
from fp.data import Result, Ok
from std.iter import next
def classify(offset: Int, value: Int) -> Result[Int, Int]: return Ok(offset + value)
def main() raises:
    var classifier = partial(classify, 1)
    var branches = partition_map(range(3), classifier, buffer=Unbounded())
    var (remaining, discarded) = branches^
    _ = discarded^
    var moved = classifier^
    _ = moved(1)
    _ = next(remaining)
