# error: raises Int
from fp_numax import indexed


def raising(var carry: Int32, var x: Int32) raises Int -> Tuple[Int32, Int32]:
    raise Int(x)


def main():
    _ = indexed().scan[raising](1)
