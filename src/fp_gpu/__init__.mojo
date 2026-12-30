"""Explicit MAX submissions for independent positions on a caller-owned stream."""

from .arrays import CompactWorkspace, CountWorkspace, WorkspaceSize, enqueue_compact, enqueue_into
from ._expression import TensorExpr, TensorSelection, tensor, resident
from .batching import Batch, BatchAxis
from fp.algebra._parallel import _ParallelMonoid as ParallelMonoid
from .algebra import (
    enqueue_reduce, enqueue_prefix, enqueue_scan, reduction_scratch, prefix_scratch,
)
from _fp_gpu._value_codec import (
    _ValueCodec as ValueCodec, _ScalarWords as ScalarWords,
    _BooleanWords as BooleanWords, _ProductWords as ProductWords,
)
from _fp_gpu._tagged import _OptionalWords as OptionalWords, _ResultWords as ResultWords

from fp.effects._submission import (
    Submission, SubmissionState, SubmissionReport, submit_and_wait,
)
from .terminals import enqueue
from fp.arrays import Costs
from .placement import Executor, DenseCosts, Exclusion, Report, execute, explain, source
from fp.iteration._placement import (
    _Backend as Backend, _Decision as Decision, _Reason as PlacementReason,
)
