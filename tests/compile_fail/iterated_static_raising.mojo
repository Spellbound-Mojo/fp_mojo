# error: no matching method in call to 'scan_left'
from fp.iteration import iterated


def step(var total: Int, var item: Int) raises -> Int:
    return total + item


def main():
    _ = iterated(range(4)).scan_left[step](0)
