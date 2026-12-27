# error: @11 invalid call to '_map_independent': violated constraint
from fp.callables import as_unary
from fp.iteration._views import _map_independent, _Stride


def checked(var value: Int) raises Int -> Int:
    raise value


def main():
    _ = _map_independent(_Stride(0, 3, 1), as_unary(checked))
