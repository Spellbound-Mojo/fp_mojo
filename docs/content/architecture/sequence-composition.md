# Composing tensor sequences

A user who wants the second and third positive values should be able to
filter first, drop one match and take two. A user who wants a running
total at each original position needs a different interpretation of the
same filter. Keep both meanings precise. This plan continues the
[composition audit](composition-audit.md) from `8019034`.

## Decisions that apply to every pass

1. The input chooses residency. Validate device context, rank, layout,
   dimensions, domains and output sizes before writing. Allocate every
   temporary beside its input. A CPU tensor, host span and GPU tensor
   have different storage contracts even when they use the same job.
2. Keep pure typed stages, native scalar types, origins and typed errors.
   An indexed operation can repeat a read. An iterator can depend on
   exact demand and callback order. Keep the two contracts separate.
3. Use existing FP views, consumers and output writers. Prefer public
   native NuMax operations for physical work. MAX owns device execution.
   No Python, device choice heuristic, new serialization, hidden fallback
   or per-dtype algorithm belongs in FP.
4. Count new traversals and full-size temporary allocations. Require a
   concrete reason for every one. A new public spelling should construct
   an existing computation. Native signatures can adapt different argument
   packs while keeping the semantics in one place.
5. Require a checked example, a reference calculation, edge cases and a
   negative case at each new boundary. Keep only verified public calls.
   Where a proposed representation fails, try another library boundary
   before recording the missing capability and a concrete reopening test.

The pure operations below assume total, repeatable predicates and
projections on their admitted domains. A projection after a guard can
be partial outside the guard. No read may pass a rejected item to it.

## Selected sequences

For input `[0, 4, -2, 5, 8]`, the positive positions are `[1, 3, 4]`.
Their logical indices are `[0, 1, 2]`. A selected slice `[1, 3)` gives
`[5, 8]`. A prefix of the original guarded input retains five positions.
A count omits the unused final projection. A later predicate must see
any earlier projections it depends on.

| Pass | Work and owner | Exit checks |
|---|---|---|
| 399 | Record the plan, source baseline and dependencies. Trace host selection, NuMax `nonzero`, `take`, `argsort`, `searchsorted` and the column writer. | Identify origin, ordering, size, scalar reads and completion for each proposed composition. |
| 400 | Isolate stable membership from gathering. Reuse the existing proof of zero or full membership. Bind a dense consumer to a selected domain with a scoped lifetime. | Compare all, none, mixed, empty, offset and physically strided inputs. No stored view can escape its position buffer. |
| 401 | Compose downstream take, drop, strict slice and logical numbering with the ordinary indexed plan. Use a continuation for arbitrary chains if native result inference needs it. | Verify numbering before and after clipping. Check invalid nested slices even for zero survivors. Keep the executing input alive through completion. |
| 402 | Run a downstream zip and both fork policies. Allow a second slot, check the shortest length and retain the original slot numbering. | Check distinct dtypes, unequal lengths, empty right input, shared producer and invalid device mixtures. |
| 403 | Reduce filtered search to composed membership. Reuse the winning projection and first-position reduction. | Leading zeros, multiple matches, no match, partial projections and multi-level reductions. The first logical match wins. |
| 404 | Compare an explicit compact-then-run reference against the deferred forms. Keep late fusion of guarded counts, prefixes, folds and scans. | Distinguish stable selection from a guard retaining every position. Document the cost of any compacted intermediate and disallow unsafe aliasing. |

## Products

Separate the local value, the owned column tree and the borrowed read
or write of each column. Each output column retains its own lifetime.
A branch may compute a local record even when that record cannot be a
tensor element. Preserve early tuple unpacking in generic clients.

| Pass | Work and owner | Exit checks |
|---|---|---|
| 405 | Propagate known product structure through the existing column allocator. Try structure from named branches before recursive inference through an opaque tuple. | Existing ordinary pair clients and nested consumer clients compile. Check mixed scalar leaves and zero extents. Reject a non-scalar leaf. |
| 406 | Let the existing ordered scan write structured emissions through the field writer. Investigate a matching product seed reader and final carry writer. | Check forward, reverse, empty rows, optional inputs and original emission coordinates. Test each seed length, type and context. Preserve the Metal guard. |
| 407 | Evaluate product regrouping against the existing ordered tree. Require readable scalar columns for every intermediate and lawful adjacent combination. | Test a noncommuting associative operation, unequal dtypes and multi-level results. Reject limits and arbitrary state updates as regrouping witnesses. |
| 408 | Check generic inference before and after specialization, including precompiled imports. Keep one writer and no tuple ABI. | Keep a single destination for scalar `run_into`. Require a separate origin and validating consumer per column before widening that API. |

## Coordinates and shapes

Treat a coordinate as a mapping from a logical position to a source
position. Shape-preserving jobs keep every extent. Shape changes require
an explicit output domain. Numbering a value before reindexing observes
its source position. Numbering it afterwards observes the new position.

| Pass | Work and owner | Exit checks |
|---|---|---|
| 409 | Reuse the existing column traversal and matrix validation to put either axis in row order. Separate the input permutation from the retained slice count. | Compare a rectangular matrix and its transpose. Include `0 × n`, `n × 0`, invalid axes and composed producers. |
| 410 | Reuse the row-fold consumer along an axis. Keep early stopping local to a slice. | Compare count, ordered accumulation, a paired result and guarded inputs. Check that a whole-tensor count cannot decide a nonuniform slice. |
| 411 | Reuse the axis mapping for prefixes and scans. Map emitted values back to their original coordinates and order seeds by the retained axis. | Test noncommuting operations, both directions, exclusive prefixes, empty slices and mismatched seed counts. |
| 412 | Examine explicit axis slicing, transpose and higher-rank domains using NuMax layout operations. Keep unchecked raw strides outside the public surface. | Preserve shape and dtype. Require checked allocation and a test for equal element counts with different extents. |
| 413 | Express concatenation and longest-input alignment as two-source reads over a checked domain. Padded positions cannot read the shorter input. | Test both empty sides, unequal lengths, padding, local optional values, chained slices and length overflow. Keep existing zip semantics. |

## Derived queries

| Pass | Work and owner | Exit checks |
|---|---|---|
| 414 | Derive first, last and emptiness from bound length and a single-position read. Reuse the search projection path. | Empty captures, strided values, one-item views and invalid slices. A real zero stays present. No complete vector copy for a dense endpoint. |
| 415 | Derive contains from equality and any, count_where from filter and count, sum_by from map and sum, and fold_map from map and combine_all. | Compare static and reusable stages, absence, negative values and an ordered monoid. Keep integral overflow obligations and numerical rounding rules. |
| 416 | Evaluate min_by and max_by with stable ties. Return the original winning item. Try an ordered consumer and compare with native arg reductions. | Equal keys at different positions, empty input, descending input and nontrivial key projection. Avoid lossy keys, undocumented NaN order and floating index encodings. |

## Variable output sizes and grouping

Keep segment boundaries, emitted values and grouped state distinct.
A stable partition preserves order independently on both sides.
For `[4, 4, 2, 4]` the runs have lengths `[2, 1, 1]`, while grouping
by value gives keys `[4, 2]` and counts `[3, 1]`.

| Pass | Work and owner | Exit checks |
|---|---|---|
| 417 | Express stable partition through complementary guards. Investigate typed branch projections for partition_map. | Disjoint outputs, all-left, all-right, empty and mixed inputs. A branch projection executes only for its side. Count predicate evaluations or state the repeatability requirement. |
| 418 | Build run starts from adjacent equality and stable compaction. Derive lengths from adjacent boundaries and the checked extent. | Empty, singleton, uniform, alternating, repeated nonadjacent keys and a long run crossing a reduction block. Keep starts, values and lengths on device. |
| 419 | Investigate sized flat_map and flatten. Use a checked length calculation, a prefix and native repeated-offset lookup or an indexed view. | Zero-length segments, exact last index, empty output and overflow before allocation. Keep arbitrary iterators and host-owned nested lists out of device kernels. |
| 420 | Investigate grouping through stable key ordering, runs and permutation to first-seen order. Reuse ordinary consumer semantics only when fresh state and ordering are preserved. | Duplicate keys with unequal values, first-seen order, within-key order, empty input, stopped consumers and unsupported key representations. No host dictionary on the device path. |

## Release checks

**Pass 421.** Check the public inventory, executable examples, docstrings,
strict site build and links. Run the precompiled core suite, compile-fail
fixtures and tooling tests. Compile the integrated tensor clients from
source and bytecode. Run the native clients without Python. Check both
accepted and refused cases on one Apple GPU, preferring the M2. Cross-compile
for CUDA locally and distinguish compilation from NVIDIA execution.
Record the result of each family, including removed probes and the
specific condition needed to revisit a boundary. Commit on main and
integrate remote main before pushing.
