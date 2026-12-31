"""List finishing preserves failure order and cleanup while validation continues."""
from fp.algebra import IdentityFamily, ListMonoid, ValidationFamily
from fp.data import Err, Ok, Result
from fp.functions import pipeline
from std.memory import ArcPointer
from std.testing import assert_equal


@fieldwise_init
struct Item(Movable):
    var value: Int
    var trace: ArcPointer[List[Int]]

    def __deinit__(deinit self):
        self.trace[].append(-self.value)


def main() raises:
    var trace = ArcPointer(List[Int]())
    def select(x: Int) {trace} -> Result[Optional[Item], List[Int]]:
        trace[].append(x)
        if x % 2 == 0:
            return Err(List[Int]([x]))
        return Ok(Optional(Item(x, trace.copy())))
    comptime Validation = ValidationFamily[ListMonoid[Int]]
    var xs: List[Int] = [1, 2, 3, 4]
    var failed = pipeline(xs^).traverse_filter[Validation](select).get()
    assert_equal(failed^.swap().to_optional().value(), [2, 4])
    assert_equal(trace[], [1, 2, -1, 3, -3, 4])

    def expand(x: Int) -> List[Int]:
        if x == 2:
            return List[Int]()
        return [x, -x]
    var values: List[Int] = [1, 2, 3]
    assert_equal(pipeline(values^).flat_traverse[IdentityFamily](expand).get(), [1, -1, 3, -3])
    var chunks: List[List[Int]] = [expand(1), expand(2), expand(3)]
    assert_equal(pipeline(chunks^).flat_sequence[IdentityFamily]().get(), [1, -1, 3, -3])
