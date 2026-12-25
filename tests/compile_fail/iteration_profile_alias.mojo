# error: use of uninitialized value 'items'
from fp.iteration._views import _IntegerProfile
from fp.iteration._view_terminals import _count_equal


def main():
    var items: List[Int] = [1, 2, 3]
    var alias = Span(items)
    var profile = _IntegerProfile[.int](items^)
    alias[1] = 0
    print(_count_equal(profile, 0))
