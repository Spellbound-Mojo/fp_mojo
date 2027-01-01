# error: invalid call to 'sum': violated constraint
from fp import indexed

def positive(var x: Int32) -> Bool:
    return x > 0

def convert(var x: Int32) -> Float32:
    return Float32(x)

def main():
    _ = indexed().filter[positive]().map[convert]().sum()
