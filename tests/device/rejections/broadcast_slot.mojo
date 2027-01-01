# error: axis broadcast requires a matrix in slot 0 and a vector in slot 1
from fp.numax import indexed


def subtract(var x: Float32, var y: Float32) -> Float32:
    return x - y


def main():
    _ = indexed().zip_with[subtract](indexed().broadcast(axis=1))
