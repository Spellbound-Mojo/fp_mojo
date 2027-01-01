# Static callable API plan

Write a transformation once, reuse it on a lazy iterator or a guarded
tensor, and let the input determine where it runs. When a function is
known at compile time, you should also be able to name it directly on
the iterator method, as you can on an array plan.

**This plan is a proposal.** The [inference experiments](overview.md#how-mojo-infers-a-callback)
and [GPU checks](overview.md#where-a-composition-crosses-the-device-boundary)
established feasibility. The right column below describes the proposed
API. The middle column works today.

| Task | Available today | Proposed |
|---|---|---|
| Transform each item | `it.map(stage[twice]())` | `it.map[twice]()` |
| Produce running totals | `it.scan_left(0, stage[add]())` | `it.scan_left[add](0)` |
| Subtract corresponding items | `it.zip_with(ys, stage[sub]())` | `it.zip_with[sub](ys)` |
| Apply two steps after a tensor guard | `query.map[ratio]().map[shift](offset).run(x)` | `query.map(transform^).run(x)` |

In the last row, `query` already filters out zero and negative values.
`transform` is an ordinary
`flow(stage[ratio](), stage[shift](offset))`. You can already pass that
value to an iterator. The tensor change lets you use the same definition
without spelling out the steps again. Keep consecutive maps as the
shortest way to write a one-off job.

## One rule for choosing a call

- Use **parentheses** to pass a value. Keep `.map(twice)`, closures,
  existing adapters for runtime pointers and user-defined callables.
  Preserve their current overloads, lifetimes and receiver modes.
- Use **brackets** to identify a function at compile time. Only runtime
  data travels with the operation. This choice says nothing about the
  execution device. An iterator still pulls items lazily.
- Use **`stage`** when you need a standalone value for `flow`, `compose`
  or another consumer. Keep `fp.arrays.stage` as the public factory.
  `stage[shift](offset)` binds the second argument. `partial(sub, x)`
  binds the first. Neither call can silently substitute for the other.

Keep the [existing callable protocols](../reference/callables.md).
Shared access alone cannot establish purity. Device computations still
require pure, non-allocating, non-raising functions and device-compatible
inputs. Keep FP execution [Python-free](principles.md#python-free-execution).

## Implementation sequence

Start with composition because it removes a reason to write two versions
of a job. Passes 287 and 288 can proceed independently of tensor support.
Keep each pass separately reviewable, with its tests and documentation.

### Pass 286 — Accept a composed final projection

Extend the existing [guarded tensor selection](../reference/numax.md#guarded-selection-and-counts)
through `job.run(x)`. Start with a unary `flow` or `compose` of shared
stages whose inputs and outputs line up. Each stage must meet the existing
trivial storage and device encoding rules. Include user-defined static
functions and runtime scalar fields. Decide eligibility from the stage
contracts, without a list of known functions or dtypes.

1. In `src/optional/fp/numax`, adapt the projection at the point where
   the guarded job prepares its GPU argument. Leave host invocation and
   the public `Composition` representation intact.
2. Read stages in execution order through `Composition._stage[i]()`.
   Reuse the array guard chain's projection composition and identity
   checks. Let `_After` store the individual fields and use ordinary
   `flow` inside the kernel. Keep the original job reusable.
3. Submit the resulting projection through the existing selection path.
   NuMax still packs matching indices and MAX still launches the work.
   Keep the same context, completion and transfer rules. Add no per-stage
   tensor, launch, synchronization, tuple encoder or CPU fallback.

**Acceptance.** Compare one composition with consecutive maps and an
independent expected result. For inputs `[-1, 0, 1, 3, 7]`, keep positive
items, compute `120 // Int64(x)`, then add three. Expect `[123, 43, 20]`
in order. Repeat with a negative offset, a four-stage chain and a
right-to-left `compose`. Check the exact output dtype, length and context.
Run the same job twice. Reject an ineligible used stage with a useful
diagnostic. Preserve all currently accepted host calls.

### Pass 287 — Share static stage construction

Keep the stateless unary and binary representations in
`fp.callables._static`. Put function inference and construction there
once. Let the public `fp.arrays.stage` overloads forward to those private
factories. Keep scalar binding and integer range facts in `fp.arrays`.
This avoids an import cycle through `fp.iteration` and keeps the scalar
overload beside its siblings.

**Acceptance.** Precompile the core without NuMax or MAX. Check that
functions of the same signature retain distinct types, stateless stages
retain zero storage on the pinned host, and different scalar values share
one type. Exercise the same stages in algebraic mapping, iteration,
`flip`, shared calls and consuming calls. Expect no public export changes.

### Pass 288 — Shorten three iterator methods

Add only the three bracket forms in the table to `Iter` in
`fp.iteration.chaining`. Each overload constructs its stage using pass
287 and delegates to the corresponding method that takes a callable.
Leave traversal, error handling and ownership with the existing adapters.

| Method | Required behavior |
|---|---|
| `map[fn]()` | Construction pulls nothing. Move each input once into the callback. Allow a different output type. |
| `scan_left[step](seed)` | Return the initial snapshot before pulling anything, even on empty input. Keep the existing copyable accumulator requirement. |
| `zip_with[fn](other)` | Pull left first and stop at the shorter input. If the right side ends first, consume one unmatched left item. |

**Acceptance.** Assert exact iterator type equality with the explicit
`stage` forms. Compare pull order, early termination, move-only values,
destruction and borrowed origins. Check specialized generic functions
and reject a runtime pointer, a capturing closure, a raising step or a
mismatched signature in brackets. Recheck ordinary calls, including
typed errors in consumers that accept them. Update the export inventory
and give each new method a tested example.

### Pass 289 — Preserve guards when the chain continues

Check whether pass 286 also handles a composition inside a longer
guarded plan. When needed, extend the same conversion to the projection
fields that `_GuardChain` has already combined. Keep `_And` responsible
for short-circuiting. Never move a projection across a predicate.

| Plan after the first guard | What must execute |
|---|---|
| `.map(transform^).map[finish]().run(x)` | Both projections, in order, only on matches. |
| `.map(transform^).count().run(x)` | The first guard alone. An unused final projection can contain host-only state. |
| `.map(transform^).filter(q).count().run(x)` | The first guard, then the transformation needed by `q`, then `q`. |

**Acceptance.** Verify empty input, no matches, all matches and mixed
matches. Include zero before guarded division. Exercise both sides of
the Metal count threshold at 65,535 and 65,536 items. Retain the
[existing optimization checks](../reference/numax.md#residency-lifetimes-and-metal-optimization-rules).
If an eligible nested case cannot preserve these semantics, keep the
rejection and document its exact scope before widening support.

### Pass 290 — Verify the public workflow

Use the same named transformation in the iterator and tensor examples.
Show ordinary value calls first, brackets for known functions and
`stage` only when building a reusable value. Update the quick lookup
tables and replace the experimental guidance once each feature ships.

- **Linux.** Check source and precompiled clients at `-O0` and `-O3`.
  Run the composition, iterator, ownership and diagnostic tests. Verify
  core-only and combined Forge package imports. Cross-compile the device
  clients and record execution separately.
- **Metal and CUDA.** Run the static iterator cases inside kernels and
  the guarded jobs through `experiments/numax/selection.mojo` on the
  A18 Pro, M2 Max when available, and a High-RAM T4. Compare completed
  outputs at both levels and check the expected Metal rejections.
  Record unavailable targets separately. The earlier M2 Max run was
  interrupted.
- **Release checks.** Follow the [verification gates](../contributing/development.md#verification-gates)
  for examples, docstrings, public declarations and package boundaries.
  Confirm Python-free execution and compare submissions with the
  equivalent sequence of maps.

## Limits of this proposal

The proposed public additions are three iterator overloads and wider
acceptance of guarded tensor projections. Keep the existing behavior of
dense tensor operations, closures, runtime pointers, mutable-only and
consuming-only callbacks. Leave borrowing predicates such as iterator
`filter` for separate review because they retain the item. Avoid parallel
families of `flow[...]`, `as_unary[...]` or `as_binary[...]` overloads.
The existing stage factory already serves those consumers.
