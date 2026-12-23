"""Let the pipeline supply the input type of a Mojo 1.3 lambda."""
from fp.functions import pipeline
from std.testing import assert_equal


def main() raises:
    var answer = pipeline(21).then(lambda (x) -> Int: x * 2).get()
    assert_equal(answer, 42)
    print(answer)
