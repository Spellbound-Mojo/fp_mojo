# error: origin_of(local)
from fp.iteration import run_lengths


def check(anchor: Int):
    var local = 1
    var outer = Pointer(to=anchor)
    var inner = Pointer(to=local)
    var expected = run_lengths(List[type_of(outer)]([outer]))
    var actual = run_lengths(List[type_of(inner)]([inner]))
    expected = actual^
    _ = expected^


def main():
    check(0)
