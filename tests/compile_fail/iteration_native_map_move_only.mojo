# error: 'map' parameter 'ResultType' has 'Copyable' type
from std.iter import map

@fieldwise_init
struct Token(Movable):
    var value: Int

def token(var value: Int) -> Token:
    return Token(value)

def main():
    _ = map[ResultType=Token](range(3), token)
