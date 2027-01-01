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

## Implementation record

The [composition audit](composition-audit.md#results-of-passes-399421)
maps the public calls to their owners. For example code, use
`docs/examples/array_job.mojo`, `docs/examples/array_rows.mojo`,
`experiments/numax/sequence_jobs.mojo` and
`experiments/numax/segment_jobs.mojo`.

### Selected positions and searches, passes 400–404

A filtered job exposes `then(job)`. It binds the sequence of accepted
values to input zero of an ordinary vector job. This gives slices,
logical numbering, zips and forks one set of rules. It also lets a
downstream job use a second input without reserving more slot numbers.
A list or span first collects the values. A tensor keeps the position
owner alive until the downstream job completes. Its projection therefore
remains available as a read. This saves a full projected vector, though a
repeated access can repeat the projection.

A search after a guard combines the tests and uses the ordinary
first-position reduction. The end of a strict slice still has to fit the
available sequence. An empty selection cannot justify a nonempty slice.
The clients exercise both fork policies, a borrowed span, an empty second
input, a positive physical stride, mixed placement and a division that
would be invalid before the guard.

### Product storage and ordering, passes 405–408

The column allocator lends a buffer to each branch under its real
origin. A field can be read back during prefix propagation. A finishing
destination can stay write-only. The same allocator supplies independent
layouts to final states and emissions. A native tuple stays local to an
invocation. Each stored scalar has its own tensor.

A fork branch may return a scalar or a scalar pair, including on a matrix.
An ordered product monoid can use a pair for scratch, prefixes and totals.
This requires a lawful explicit parallel witness. An arbitrary pair of
folds still runs in order. A seeded scan can take two contiguous seed
columns and emit two scalar fields of different types. Either state or
emission can also be scalar. The scan visits each original position once.

The 1,031-item prefix test combines the first nonzero value with an
independent sum. It checks propagation through more than one level.
A reverse column scan checks that the step receives the correct seed
and writes to its original coordinate. Empty columns preserve both seed
fields. A mismatched second seed must fail, even if the first fits.

### Coordinates and derived queries, passes 409–416

`axis=0` visits a column in increasing row order. `axis=1` keeps the
original row behavior. One permutation suffices for ordered totals, both
phases of prefix propagation, independent folds, scan emissions and
matrix transpose. A rank-preserving slice delegates its rectangular
copy to NuMax. A flatten uses the same linear read as an ordinary map.
Chaining checks combined length once. Alignment uses each view's checked
optional lookup. It can combine unequal lengths without allocating pad
values or reading past the shorter side.

Dense endpoints check length before a one-element read. Membership,
conditional counts and mapped reductions build existing jobs. Host key
extrema delegate to the iterator reductions. The initial tensor prototype
used NuMax's native argument reductions. On the A18 Pro at `-O0`,
maximizing the squared key of `[-2, 4, 2, -4, 3]` incorrectly returned
`-2`. The shipped tensor implementation uses the ordered product tree.
It combines a logical position and key with the library's existing
`_KeyedExtremum` semigroup. A missing position supplies the identity.
No key value is reserved. The order contract requires finite floating
keys. The tree can regroup adjacent intervals while preserving earlier
ties. It reads the winning item only after checking for absence.

### Segments, passes 417–420

| Operation | How the result size is found | Where work and storage go |
|---|---|---|
| Partition | Two independent stable selections | Tests may run repeatedly. A `Result` classifier keeps its payload local until an optional projection selects the branch. |
| Runs | Compact flags for the first item and every change from its predecessor | Each result reads its first key and the distance to the next boundary or the input end. |
| Expansion | Read the last inclusive `Int64` prefix of checked sizes | NuMax cumulative sum and right-sided `searchsorted` give the source index. The preceding prefix gives the local offset. No emitter runs for a zero length. |
| Groups | Find runs in stable key order | Sort original run heads to recover first-seen order. Each interval calls the same range fold as an ordinary row, including its own stopping state. |

The expansion input and output lengths must fit `Int32`. A negative
size contributes one more than the maximum permitted output length.
Even if every item is invalid the sum fits `Int64`. This rejects negative
lengths and excessive output before allocating the output while reading
just one total. A long test places a zero and a double emission on
opposite sides of a block boundary.

For 1,031 items containing the key 2 at positions 0, 1,024 and 1,030,
the pinned CPU sort led to keys `[1, 2]` instead of `[2, 1]`. The CPU
ordering now uses the standard sort with original position as a
tie-breaker. NuMax's device sort already compares that pair. The test
also stops after two items per key. This catches a permutation that
restores key order but scrambles equal-key values.

### Boundaries for future changes

- `then` accepts a vector job with an ordinary result. A seeded scan has
  a separate seed argument. Keep its existing guard semantics. Any
  expansion of this contract needs a way to supply and validate the
  additional seeds before binding.
- A map returning an opaque nested tuple still lacks a verified generic
  result type in Mojo 1.3. Use a fork with known branches. Reconsider
  arbitrary nesting when generic clients can unpack and read each field
  from both source and package imports. A destination for a product
  would also have to validate every column and cross-column alias.
- Axis folds, prefixes, scans and transpose target contiguous matrices.
  Higher ranks support flattening and strict axis slicing. A wider
  permutation must validate the full output shape and every axis,
  including equal products with different extents.
- Tensor grouping accepts an integral key and a scalar fold result.
  Supporting other keys requires an ordering consistent with equality on
  both paths. Tensor expansion needs an explicit nonnegative size and an
  independent emitter. Host dictionaries, unsized iterators, raising
  callbacks and scheduling stay with their existing owners.

### Implementation cost

From `8019034` through `5cc154f`, the source tree gained 1,329 lines
net. Of those, 451 are docstrings, 201 are other blank lines, 30 are
comments and 647 are declarations or implementation. The diff adds
one explicit loop over tensor dimensions for slice bounds. It adds
no new traversal loop over elements and no new device kernel.

### Qualification, pass 421

Checks used Mojo 1.3.0 and the locked NuMax 0.5.0 environment. The
Linux workstation compiled and ran the core package. The runtime suite
passed 1,189 checks, the diagnostic suite rejected all 2,987 fixtures,
and all 127 tooling tests passed. Both standalone array examples passed
from source and bytecode at `-O0` and `-O3`. The public inventory, API
JSON and docstrings were checked separately.

The integrated build covered 18 Linux client configurations in the
Python-free execution environment and 12 CUDA builds for `sm_75`.
The sequence and segment clients were rebuilt from both source and
bytecode after the extrema change. All 100 device rejection checks
passed. CUDA compilation was local. No NVIDIA runtime was used.

The M2 went offline before testing. The A18 Pro ran the ARM package
client and the Metal clients with the native toolchain. The tests
include a 1,031-row column prefix, repeated keys spanning sort blocks,
zero-size expansion segments, guarded projection, paired seeds, mixed
contexts and empty shapes. The targeted regression for a tied maximum
passed at `-O0` and `-O3` after switching to the ordered product.
The complete packaged sequence client passed at all four optimization
levels. The segment client passed at `-O0` and `-O3`. Both also passed
from source at `-O3`. These checks include the expected refusals for
operations outside their supported Metal optimization levels.
