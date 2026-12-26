"""Select the size of the existing fusion controls without changing suite arguments."""

from std.sys import argv
from std.testing import assert_true
from bench_fusion import compare


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else 1 << 20
    assert_true(n >= 0)
    compare(n)
