# error: origin_of(local["element"])
from fp.data import Result, Capture, raise_on_err
from std.testing import assert_equal

def capture[R: Movable & Deinitable, //, F: def() -> R](
    function: F
) -> Result[R, Never]:
    return Capture().run(function)

def capture[R: Movable & Deinitable, X: Movable & Deinitable, //, F: def() raises X -> R](
    function: F
) -> Result[R, X]:
    return Capture[X]().run(function)

def forward[R: Movable & Deinitable, //, F: def() -> R](
    function: F
) -> Result[R, Never]:
    return capture(function)

def forward[R: Movable & Deinitable, X: Movable & Deinitable, //, F: def() raises X -> R](
    function: F
) -> Result[R, X]:
    return capture(function)

def capture[A: Movable & Deinitable, R: Movable & Deinitable, //, F: def(var A) -> R](
    function: F, var first: A
) -> Result[R, Never]:
    return Capture.take(first^).run(function)

def capture[A: Movable & Deinitable, R: Movable & Deinitable, X: Movable & Deinitable, //, F: def(var A) raises X -> R](
    function: F, var first: A
) -> Result[R, X]:
    return Capture[X].take(first^).run(function)

def forward[A: Movable & Deinitable, R: Movable & Deinitable, //, F: def(var A) -> R](
    function: F, var first: A
) -> Result[R, Never]:
    return capture(function, first^)

def forward[A: Movable & Deinitable, R: Movable & Deinitable, X: Movable & Deinitable, //, F: def(var A) raises X -> R](
    function: F, var first: A
) -> Result[R, X]:
    return capture(function, first^)

def raise_view[V: Movable & Deinitable](var value: V) raises V -> Int:
    raise value^

def check(anchor: List[Int], local: List[Int]):
    var anchor_view = Span(anchor)
    var local_view = Span(local)
    comptime Local = type_of(local_view)
    def borrow() {local_view} -> Local: return local_view
    var bad: Result[Int, type_of(anchor_view)] = forward(raise_view[Local], local_view)
    _ = bad^

def main():
    var owner: List[Int] = [3]
    var local: List[Int] = [7, 11]
    check(owner, local)
