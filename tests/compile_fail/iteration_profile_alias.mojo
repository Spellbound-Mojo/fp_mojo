# error: use of uninitialized value 'items'
from support.profile import _IntegerProfile
from support.count_equal import _count_equal


def main():
    var items: List[Int] = [1, 2, 3]
    var alias = Span(items)
    var profile = _IntegerProfile[.int](items^)
    alias[1] = 0
    print(_count_equal(profile, 0))
