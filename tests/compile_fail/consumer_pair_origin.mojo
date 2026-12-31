# error: origin_of(local)
from support.consumers import Observed


def check(ref anchor: Int):
    var local = 2
    var pair = Observed[Int, Never, origin_of(anchor)](Pointer(to=anchor)) & Observed[Int, Never, origin_of(anchor)](Pointer(to=anchor))
    pair = Observed[Int, Never, origin_of(anchor)](Pointer(to=anchor)) & Observed[Int, Never, origin_of(local)](Pointer(to=local))
    _ = pair^


def main():
    check(1)
