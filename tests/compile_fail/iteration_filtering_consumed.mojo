# error: @15 use of uninitialized value 'predicate'
# error: @19 use of uninitialized value 'optional'
# error: @23 use of uninitialized value 'expand'
from fp.iteration import filter, filter_map, flat_map
from std.iter import iter

@fieldwise_init
struct State(Movable):
    var value: Int

def main():
    var first = State(2)
    def predicate(value: Int) {var first^} -> Bool: return value > first.value
    _ = filter(iter(range(3)), predicate^)
    _ = predicate(1)
    var second = State(2)
    def optional(var value: Int) {var second^} -> Optional[Int]: return Optional(value + second.value)
    _ = filter_map(iter(range(3)), optional^)
    _ = optional(1)
    var third = State(2)
    def expand(var value: Int) {var third^} -> List[Int]: return [value, third.value]
    _ = flat_map(iter(range(3)), expand^)
    _ = expand(1)
