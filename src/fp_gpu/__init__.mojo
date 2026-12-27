"""Explicit MAX submissions for independent positions on a caller-owned stream."""

from .arrays import CompactWorkspace, enqueue_compact, enqueue_into
from ._expression import TensorExpr, tensor
from .batching import Batch, BatchAxis
from _fp_gpu._value_codec import (
    _ValueCodec as ValueCodec, _ScalarWords as ScalarWords,
    _BooleanWords as BooleanWords, _ProductWords as ProductWords,
)
from _fp_gpu._tagged import _OptionalWords as OptionalWords, _ResultWords as ResultWords
