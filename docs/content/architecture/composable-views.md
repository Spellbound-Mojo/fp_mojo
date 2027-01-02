# Composing tensor views

An indexed job should accept its own results as input. Keep native values
between steps and let the shape and storage decide how to read them.
This plan follows the [composition audit](composition-audit.md) and
[structured jobs](structured-jobs.md). Each group includes its own
negative cases and a consolidation check.

## Contract

* Bind borrowed tensors through the existing input slots. Check all
  participating shapes, lengths, dtypes and contexts before touching
  output. A slot is still a physical tensor. A typed group of adjacent
  slots is one logical value. The type distinguishes an ordinary pair
  from a tagged optional with the same layout.
* Keep the native pair, Optional or Result inside a callback. Use the
  same tag convention as the writer. A zero flag means absent or error.
  An inactive payload has no meaning. Composing decoders and ordinary
  maps must be possible without creating an array of records.
* Preserve the order of accepted elements. A projection can be partial
  outside its predicate. A rejected element must never reach it. Empty
  structured outputs have one zero-length vector per leaf.
* Preserve repeated exclusive ends. Each segment has its own initial
  state, stopping condition and finalization. A reverse scan reverses
  visits within each range and writes at original positions. No two
  ranges may write the same slot, even when a caller has aliased the
  endpoint tensor. Reject invalid offsets before a parallel write.
* Treat layout, logical position and physical address as distinct.
  Numbering before a coordinate change refers to the source. Numbering
  after it sees the output order. A transformation can change dimensions
  without changing element count. Validate axes even for empty tensors.
* Keep pure callbacks non-raising. Retain input owners until completion.
  No implicit transfer or CPU fallback. MAX owns independent scheduling
  and NuMax owns supported numerical collectives and storage. Expose
  waits, temporary buffers and any host validation read in the reference.
  Keep Python out of the execution path.

## Structured values

| Pass | Work and exit check |
|---|---|
| 476 | Trace a scalar and a tagged pair through binding, selection, storage, and scan. Record which operations require a scalar address and which only require an indexed read. |
| 477 | Bind `indexed().columns[T]()` to consecutive slots. Preserve the starting slot and require matching lengths even for vectors. Test mixed dtypes, missing columns, nonzero starting slots and a shorter unrelated zip. |
| 478 | Decode pairs and Optionals with the existing field order. Check absent, present zero, empty and strided vectors. Compare with a callback applied before storage. |
| 479 | Decode Result with the same success convention as the writer. Round trip unequal payload widths and verify both branches. Compose decoded values with ordinary jobs to form larger products. |
| 480 | Check equal shapes on multidimensional columns. Exercise a map, a consumer and the existing output validation. Reject type, shape and context mismatches before writes. |
| 481 | Generalize the stable gather to allocate the projection's column form. Keep the proof for all or no matches. Test mixed, empty and uniform selections with a partial projection. |
| 482 | Reuse the decoder for typed scan seeds. Test final state as a subsequent seed, including empty rows. Preserve the scalar and pair calls and reject incompatible tag and payload dtypes. |
| 483 | Remove separate decoding or selection loops. Audit scalar-only users of compaction separately, including destinations, grouping and size-producing continuations. |

## Uniform and packed rows

| Pass | Work and exit check |
|---|---|
| 484 | Make an ordered range start and length the scan loop's only positional inputs. Check existing list, vector, matrix and reverse behavior. |
| 485 | Supply ranges from a constant width or resident exclusive ends. Share carry initialization, transitions, coordinate restoration, allocation and completion. Keep axis ordering independent of boundaries. |
| 486 | Check the endpoint invariant before writes. Test decreasing ends, a bad final end, zero rows and repeated ends. A host validation read may copy a scalar decision only. |
| 487 | Map the packed values using ordinary jobs. Preserve segment ownership and independent reuse. Verify empty segments survive another fold. |
| 488 | Zip corresponding values only after checking all endpoints and residency. Reject equal totals with different partitions. Preserve ordinary vector zip semantics elsewhere. |
| 489 | Express a per-segment search through a stopping consumer. Test absent, first, later and repeated matches. Reuse Optional storage. |
| 490 | Feed one seed per segment to the common transition. Test unequal lengths, empty segments, reverse visits, wrong seed counts and structured emissions. |
| 491 | Derive segment prefixes from the monoid transition used by host prefixes. Test inclusive, exclusive, reverse and identity on empty ranges. Retain the uniform parallel prefix implementation. |
| 492 | Compare packed results with independent slices. Verify low optimization refusal on Metal where the scan or fold is unsafe. Check ownership after the original packed owner goes out of scope. |

## Coordinate composition

| Pass | Work and exit check |
|---|---|
| 493 | Represent an axis change by output extents, base and signed logical strides. Separate the bound vector length from the first input's physical size. |
| 494 | Compose permutations, reversal and transpose with one coordinate calculation. Reject repeated, omitted and out-of-range axes. Check inverse permutations and double reversal. |
| 495 | Express a strict half-open axis slice by shifting the base and shortening one extent. Preserve rank. Check both sides of a permutation and an empty interval. |
| 496 | Preserve row-major flattening after reordering. Avoid an intermediate resident output between adjacent coordinate operations. Test padded input and indexed projections. |
| 497 | Apply typed maps after a coordinate change through the ordinary indexed mapping machinery. Check noncommuting maps and original versus transformed indices. |
| 498 | Feed transformed dimensions into existing axis consumers. Let NuMax reduce a rendered tensor where it needs physical storage. Test axis sums, empty slices and other consumers that can use the bound view directly. |
| 499 | Check positive physical strides for overflow and lifetime. Extend reads only where the result can use a safe dense layout. Keep disjointness and contiguous destination checks. |
| 500 | Extend explicit axis broadcast to singleton dimensions where alignment is unambiguous. Verify asymmetric and higher-rank cases. Never infer a broadcast from an ordinary zip. |
| 501 | Delete replaced shape-specific execution paths. Check scalar and structured results, ordering, output rank, strict diagnostics and completion. |

## Integration

| Pass | Gate |
|---|---|
| 502 | Compare old and new execution owners. Remove redundant validation, traversal and storage code. Keep required Mojo signature adapters small. |
| 503 | Run focused clients from source and the combined package on Linux. Check the core tests, negative cases, tooling and public inventory. Verify native binaries without Python. |
| 504 | Run ARM and Metal on one Apple machine. Cross-compile for CUDA on Linux. Record runtime evidence separately from target compilation. Do not infer untested backend behavior. |
| 505 | Publish verified calls, limits and costs. Build the site strictly, check links, inspect the diff and integrate remote main before pushing. |

The acceptance criterion is a shared execution owner for each operation.
A new spelling alone does not count. Arbitrary record serialization,
unsized producers, dynamic scheduling and asynchronous graph execution
are outside the contract. Document the exact supported forms and any
failed probes with the results.
