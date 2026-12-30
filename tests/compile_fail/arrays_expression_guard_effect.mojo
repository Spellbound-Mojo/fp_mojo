# error: no matching method in call to 'filter'
from fp.arrays import indexed


def checked(var x: Int32) raises -> Bool:
    return x > 0


def main():
    _ = indexed().filter[checked]()
