# error: @7 invalid call to '_check_parallel': '_check_parallel' parameter 'P' has '_ParallelMonoid' type
from fp.algebra import SIMDSumMonoid
from fp.algebra._parallel import _check_parallel


def main():
    _check_parallel[SIMDSumMonoid[.float64, 1]]()
