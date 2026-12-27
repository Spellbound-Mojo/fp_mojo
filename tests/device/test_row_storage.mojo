"""Allocation requirements and capacity admission agree at native integer limits."""

from std.testing import assert_equal, assert_true
from _fp_gpu._rows import _row_requirements, _row_storage_fits


def check[words: Int]() raises:
    for rows in [0, 1, 31, 32, 33, 1025, Int.max // words]:
        for answers in [1, 3]:
            var requirements = _row_requirements[words](rows, answers)
            var required = requirements.take()
            assert_equal(required.scratch, max(1, rows * words))
            assert_equal(required.answer, answers * words)
            assert_true(_row_storage_fits[words](rows, required.scratch, required.answer, answers))
            assert_true(not _row_storage_fits[words](rows, required.scratch - 1, required.answer, answers))
            assert_true(not _row_storage_fits[words](rows, required.scratch, required.answer - 1, answers))
    assert_true(not _row_requirements[words](-1))
    assert_true(not _row_requirements[words](0, 0))
    comptime if words > 1:
        assert_true(not _row_requirements[words](Int.max // words + 1))
        assert_true(not _row_requirements[words](0, Int.max // words + 1))


def main() raises:
    check[1]()
    check[3]()
    check[8]()
