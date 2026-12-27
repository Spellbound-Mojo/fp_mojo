"""Bind the shared row layout to the MAX launch width."""

from max.gpu import WARP_SIZE
from fp._internal.levels import LevelLayout, _MaxPositions


comptime WarpPlan[prefixes: Bool] = LevelLayout[WARP_SIZE, _MaxPositions, prefixes]
