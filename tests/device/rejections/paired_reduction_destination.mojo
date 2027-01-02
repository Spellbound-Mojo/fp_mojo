# error: destination must match the reduction
from fp.numax import indexed
from numax.core.tensor import Static
from range_jobs import Both
from column_jobs import fields


def main() raises:
    var x = Static[.int32, 3]()
    var out = (Static[.int32, 1](), Static[.float32, 1]())
    indexed().map[fields]().combine_all[Both]().run_into(out, x)
