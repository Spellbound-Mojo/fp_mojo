"""Lazy computations over independently readable positions."""

from ._expression import ArrayBinding, Expression
from ._plan import ArrayJob, Plan, slot
from ._stages import stage
from .indexed import Indexed, Selection, indexed
from ._terminals import Count, Compact, Dense, Reduction, Prefix, Scan, scan
from .terminals import prepare, run
from fp.algebra._parallel import ParallelMonoid
from fp.iteration._lanes import Above, AtLeast
from ._execution import ArraySource, Execution, Executor, source, Report, Costs, DenseCosts, Exclusion, Backend, Tuning, EstimateSource
from ._math import add, subtract, multiply, square, square_root, absolute, convert, positive_quotient
