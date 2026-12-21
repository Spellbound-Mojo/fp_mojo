# Functions and partial application

`fp.functions` provides eager application with `identity` and `pipe`, function
composition with `flow` and `compose`, argument flipping with `flip`, partial
application with `partial`, and explicit pair adaptation with `tupled`. The reusable callables implement the fixed-arity
protocols in [fp.callables](callables.md). Pipelines and compositions share the
same stage planner and traversal.

## Semantics

```text
identity(x)                      = x
pipe(x)                          = x
pipe(x, f0, f1, ..., fn)         = fn(...f1(f0(x))...)
flow(f0, f1, ..., fn)(args)      = fn(...f1(f0(args))...)
compose(fn, ..., f1, f0)(args)   = fn(...f1(f0(args))...)
flip(f)(a, b, rest)              = f(b, a, rest)
partial(f, a, b)(rest)           = f(copy(a), copy(b), rest)
tupled(f)((a, b))               = f(a, b)
untupled(f)(a, b)               = f((a, b))
first[Other](f)((a, b))         = (f(a), b)
second[Other](f)((a, b))        = (a, f(b))
split(f, g)((a, b))             = (f(a), g(b))
merge(f, g)(a)                  = (f(copy(a)), g(a))
```

These equations describe logical calls. `args` is zero, one or two arguments for
`flow` and `compose` (the arity of the first-applied stage), the two swapped
arguments plus any remaining ones for `flip`, and a borrowed argument pack for
`partial`.

The rules shared by every form:

1. **Construction does not call the target.** Creating a composition, flipped
   callable or partial stores what a later call needs. `partial` copies its
   bound arguments at construction; the others only move their components in.
2. **Each reached stage runs once, in order.** A raised error stops the chain:
   later stages do not run, and the payload keeps its exact type.
3. **Values move or borrow as the receiving stage declares.** There are no
   intermediate collections, dynamic dispatch or extra copies.
4. **The first stage sees the call's arguments; later stages see one value.** A stage
   that returns a tuple, a `Result` or a pointer passes it whole. Nothing is
   unpacked or short-circuited implicitly.
5. **Adjacent stages must agree at compile time.** An input type that does not
   equal the previous stage's output is a compile error naming the stage.

Function composition and monadic bind differ in how they handle a `Result`.
`pipe`, `flow` and `compose` pass the whole value to the next stage, including
an `Err`. `Result.flat_map` calls the next computation only for `Ok`; an `Err`
passes through unchanged. Generic code uses `flat_map[ResultFamily[E]]`, and
native `Optional.and_then` keeps its standard meaning. Separately,
`std.iter.chain` concatenates sequences.

## Pair adaptation

`Tupled` changes a binary callable's input shape to one native pair. The factory
moves the callback; its shared, mutable and consuming methods borrow or move
that same owner through existing receiver views. The unary shared-view marker
allows named wrappers to be reused without copying captures. Native factories
use the existing ABI descriptor and `NativeBinary`, rather than a new native
call boundary. Captured binary closures use `BinarySignature.capture` first.

`callables.products._call_pair_as` owns pair-to-binary invocation. It delegates
element transfer to `_take_pair` and receiver/error selection to
`_binary_once_as`. `Tupled`, native two-argument n-ary application, and library
callbacks in lazy zip/index mapping share this owner. Lazy native callbacks
retain their existing mutable native invocation convention; that branch still
uses the same `_take_pair` ownership primitive. Adapting a pair never changes
which receiver mode a consumer requests, promotes an error without the existing
compatibility proof, or unpacks tuples implicitly in composition.

`untupled` reverses the input adaptation using `flow(_Pair[A, B](), f)`.
`Untupled` is an alias for that binary composition; it adds no storage, receiver
selection, error joining or invocation path. The existing `_Pair` moves both
arguments into a native tuple. The factory's exact `F.Arg == Tuple[A, B]`
constraint infers the element types for concrete callbacks and rejects other
shapes. Generic callers can supply the element types already known to them and
use the composition's associated `Error`, retaining its native specialization.
The composition planner's capability proof admits shared, mutable and consuming
pair consumers without weakening any receiver requirement.

Native factories share `native_factories` with `as_unary` and the other function
adapters. Literal no-return signatures admit symbolic-input pointers by value:
there is no unresolved result ABI, and borrowing that fallback would allow
Mojo to select a typed-result alternative whose input ABI cannot yet be proven.
One literal signature per effect admits both memory and register inputs;
additional register-specific no-return alternatives would be ambiguous.
The pointer still enters the same native owner without invocation. This rule
also fixes generic no-return forwarding through the existing unary, binary,
pair-projection and composition factories. Typed-result admission keeps its
existing temporary borrow when the result ABI is symbolic.

`first` and `second` follow
[Cats' `Strong` pair transformations](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/arrow/Strong.scala).
Their public `MappedPair` is the existing product-mapping owner, with
`_MapPair` retained as an internal alias for State, Writer and effect transport.
The original mutable and consuming paths still delegate to `_map_pair`.
A shared path adds only a `_SharedUnaryRef` and delegates to that same function;
its view marker enables named reuse in supported unary operations.

`_map_pair` remains the sole owner of selecting a pair element, transferring
both elements through `_take_pair`, invoking the callback and assembling the
result. Native error unwinding releases the untouched element. No product
mapping loop or second callback storage has been introduced. The factory's
`Other` type describes the element that is not transformed; the input callback
cannot infer that future argument before the pair is supplied.

Native factories use the canonical `native_factories` descriptor, including
its literal no-value signatures. Native no-return callbacks leave a
`type_of(None)` element in the returned tuple; explicit `NoneType` stays
distinct. The same pair mapping owner supports both, including move-only
untouched elements. Capturing unary closures enter through the existing
`as_unary` adapter.

`split(left, right)` follows
[Cats' `Arrow.split`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/arrow/Arrow.scala):
compose `first(left)` followed by `second(right)`. Each callback supplies the
other projection's untouched type, so the caller needs no `Other` annotation.
`Split[F, G]` names that existing composition; it adds no storage or invocation
path. The composition planner retains exact error compatibility and receiver
capabilities, and its normal execution order skips the right callback after a
left-side failure. These callbacks can have effects, so their order matters.

Native/library and native/native factories use the same `native_factories`
descriptor as single callback admission, with distinct temporary borrow origins
for each pointer. The generated cross product is limited to native signatures;
every body immediately delegates to the library factory. Existing single
callback signatures retain their original parameter names and placement.

`merge(left, right)` follows Cats' `Arrow.merge`: duplicate the input, then
apply `split`. Mojo's owned arguments make the duplication explicit. The
internal `_Duplicate` primitive in `callables/_transforms` makes exactly one
native copy for the left branch and transfers the original to the right.
The common `_MergeInput` condition requires identical callback input types
and `Copyable`; both library and native factories use that same condition.

The factory prepends `_Duplicate` using composition's existing `.compose`
operation. `Merge` therefore has one flat three-stage tuple, with no nested
callback owner, new runner or second error policy. Callback captures can remain
move-only even though the input is copyable. `split` and `merge` share a native
admission generator; only the input compatibility condition and descriptions
differ. Tests observe the copy count, distinguish copy from original, and
check cleanup when either branch raises or lazy work is abandoned.

## Pipelines

`pipe(value, stages...)` applies stages left to right. Every stage the planner
sees is a library value whose own contract fixes its types. Two to eight plain
functions reach it through fixed-arity overloads that spell each stage as a thin
signature, infer its error (`Never` for a non-raising function) and store it as a
`_ThinFunction`; a variadic pack keeps a plain function's type but not its
signature, which is why these overloads are per stage count. Closures become
stages through `as_unary`, which moves them into a `NativeUnary`. Partials and
compositions are stages as they are.

Two-stage mixed `flow` and `compose` normalize only the plain native stage.
Their generated signatures reuse native factory ABI evidence, preserve the
exact stored pointer type, and pass the adapted value and original library
stage to `Composition`. Its constructor remains the owner of stage validation;
the plan and shared, mutable and consuming runners are unchanged. No capture
copy or callback invocation occurs at admission. Generic callers still need
to preserve the native signature before reaching this boundary: a concrete
register pointer cannot be converted to an unconstrained memory signature
inside a user wrapper. Generic library callable contracts avoid that conversion.

The same native factory descriptor supplies inferred two-stage mixed `pipe`.
Its library stage is a borrowed `Unary`, matching the original immediate
pipeline contract. The generated overload constructs only the native pointer
adapter and forwards both stages to `pipe`; it introduces no composition
storage or new runner. The planner keeps native no-value output distinct from
an explicit `NoneType` result. Existing `E` and `Results` bindings stay on
their original explicit overloads, which retain their promotion contract.

`Composition.then` and `Composition.compose` follow the incremental workflow of
[Cats' `AndThen`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/data/AndThen.scala)
with native static storage. Both delegate to `_extend`, which consumes the
old cell tuple and uses native tuple concatenation to add one Optional cell.
Execution direction and the requested end determine the physical insertion
point. `.then` retains the entry arity; `.compose` adopts the new first stage's
arity. The original first stage then becomes an ordinary unary stage, checked
by the same planner. Repeated extensions retain one tuple containing the
original stages and each added stage. A stage that is itself a composition
keeps its explicit grouping.

The existing constructor and extension share `_validate`, which uses the original
planner's stage, arity and error checks. The extended type uses known-length
`TypeList.Tabulate`. Concat and tabulate spell symbolic packs differently, so
extension asserts exact cell-tuple equality before the checked native expression
rebind. The fieldwise constructor then stores that tuple; no callback, capture
copy or new invocation loop is introduced. Both native admission methods use
the same `native_factories` descriptor and delegate to this library-stage owner.

A pipeline's result type is inferred from the stages. `functions._stages` builds
one compile-time plan (`_Plan`) from the stages' types: it tabulates each stage's
result type as a `TypeList` with a known length and reduces it to the final
type. It uses a known-length `tabulate` because Mojo 1.1's general `TypeList`
slice leaves a deferred bound that hides concrete result types from callers.

The plain-function overloads of `pipe`, `flow` and `compose` are generated by
`scripts/generate_plain_overloads.py`, which a tooling test keeps in step with
the source. Each later stage names its own input type, so a call whose functions
do not line up still selects its overload and reaches the per-stage check, which
names the stage and both types instead of a generic mismatch.
Their shared `_type_name` formatter names native no-value output as
`type_of(None) (no return value)`, rather than reflection's unprintable internal
stub. Explicit `NoneType` remains separately named and separately checked;
the formatter does not introduce a conversion or relax stage equality.

Errors combine by identity. Stages that do not raise, including those declared
`raises Never`, add no error type. If every stage is non-raising, the pipeline
is too. Otherwise every inhabited error type must be identical, and that type
is the pipeline's error.
Different error types must be normalized explicitly. The explicit forms,
`pipe[E=Failure](...)` and `pipe[Results, E](...)`, state the error or every
result type directly.

Inside an enclosing generic function that forwards library-value stages, store
`pipe[E=E](value^, *stages)`, assert
`type_of(result) == R` at compile time and return `rebind_var[R](result^)`. The
assertion is required: on Mojo 1.1 a `rebind` alone accepts some distinct structs
with identical layout, so it cannot serve as the nominal type check.

### Chained pipelines

For Mojo 1.2, `pipeline(value).raising[E]()` selects native errors before
admitting callbacks. Each `then` delegates to `call_once`; it consumes the
whole value and selects the returned native family or Identity. Custom output
families use `then[Family]`. Folds delegate to the existing iterator drivers,
traversal selects its target family, and combinations use the existing
Applicative product runner. These are signature adapters with no separate
execution loop. The [generic wrapper guide](../guides/generic-wrappers.md)
describes admission checks; the [compatibility inventory](../guides/compatibility.md)
records source/package qualification.

### Generic stages over inferred families (proposed)

Status: proposed and prototyped; not yet implemented.

Concrete chains need no annotations: `pipeline(value)` selects the family
from the value's type (`FamilyOf[V]`), and each stage checks its callback
against that family. A function that is generic over the value type is
different. Mojo cannot infer a return type, and a caller must prove every
`where` clause of the stages it calls. So a generic wrapper spells the
stage's descriptor three times: once in `where`, once as its raised type
and once as its return type. It also spells the family, downcast to the
capability the stage needs:

```text
def keep[V: Movable & Deinitable, P: BorrowCallContract & Movable & Deinitable](
    var values: V, var predicate: P
) raises FilterContract[downcast[FamilyOf[V], Filterable], V, P].Error
  -> FilterContract[downcast[FamilyOf[V], Filterable], V, P].Out
  where FilterContract[downcast[FamilyOf[V], Filterable], V, P].Compatible:
    return pipeline(values^).filter(predicate^).get()
```

A two-stage wrapper must also nest the first descriptor's `Family` and
`Out` inside the second descriptor.

#### Constraints

- **Admission stays in `where`.** A `comptime assert` in the method body
  would let generic callers skip the clause, but Mojo compares embedded
  origins only in signature constraints. On Mojo 1.2 an assertion that
  `A == B` admits two `Span`s from different owners, which the equivalent
  `where` clause rejects. Moving element and `*Compatible` checks into
  bodies would admit a callback typed for one owner's views on another's.
  That option was prototyped and rejected; see the
  [generic code limits](native-boundaries.md#generic-code).
- **Mojo cannot infer return types.** A wrapper still names its `Out` and
  `Error`.
- **Evidence follows spelling.** A wrapper's clause proves a stage's clause
  only when the two match after aliases expand. On Mojo 1.2, moving an
  expression into a different Boolean alias can change symbolic overload
  inference. A descriptor must therefore expand to exactly the expression
  that the Pipeline stage checks.
- **There is one selection rule.** Descriptors select the family through
  `FamilyOf`, the same rule `pipeline(value)` uses, and add no second
  recognizer. Free functions keep their rejecting default for plain
  values, so these descriptors describe Pipeline stages. A wrapper around a
  free function keeps naming its family.

#### Design

Add one value-keyed descriptor per collection stage to
`fp.algebra.contracts`. Each is a small struct that forwards an existing
descriptor's `Family`, `Out` and `Error`. Its family defaults to
`FamilyOf[V]`, downcast to the stage's capability exactly as the Pipeline
method does. Its `Compatible` is the capability check and the existing
descriptor's `Compatible`, plus any check only the Pipeline stage makes:

| Stage | Descriptor | Forwards | `Compatible` adds |
|---|---|---|---|
| `map` | `MapOf[V, F, I = FamilyOf[V]]` | `MapContract[I, V, F]` | nothing |
| `flat_map` | `BindOf[V, F, I = FamilyOf[V]]` | `BindContract[downcast[I, Monad], V, F]` | `conforms_to(I, Monad)` |
| `filter` | `FilterOf[V, P, I = FamilyOf[V]]` | `FilterContract[downcast[I, Filterable], V, P]` | `conforms_to(I, Filterable)`; the filtered family is a Functor |
| `filter_map` | `FilterMapOf[V, F, I = FamilyOf[V]]` | `FilterMapContract[downcast[I, FunctorFilter], V, F]` | `conforms_to(I, FunctorFilter)` |
| `traverse` | `TraverseOf[G, V, F, I = FamilyOf[V]]` | `TraverseContract[downcast[I, Traversable], G, V, F]` | `conforms_to(I, Traversable)` |
| `fold_left` | `FoldOf[V, F, I = FamilyOf[V]]` | none; `Out` is `F.First`, `Error` is `F.Error` | the stage's existing fold admission |

`fold_left` had no public descriptor, so `FoldOf` states its admission
itself: the step's second argument is the source element, the step is
repeatable, and it returns its accumulator type. The accumulator type comes
from the step's first argument, so the wrapper does not name it.

The wrapper above becomes:

```text
def keep[V: Movable & Deinitable, P: BorrowCallContract & Movable & Deinitable](
    var values: V, var predicate: P
) raises FilterOf[V, P].Error -> FilterOf[V, P].Out where FilterOf[V, P].Compatible:
    return pipeline(values^).filter(predicate^).get()
```

Each covered stage's library-callback overload declares its admission as its
descriptor's `Compatible`, for example
`where FilterOf[Self.V, C, Self.I].Compatible`. A wrapper's clause then
proves the stage's clause by construction, and admission keeps one
implementation, shared by the stage and its descriptor. `fold_left` keeps
`C.First == A`, because its accumulator is a method parameter.
Native-callback overloads keep their own clauses, including the
calling-convention guards (`not conforms_to(R, RegisterPassable)` and
similar) that tell them apart.

Nothing else changes. No execution, validation, ownership or error handling
is added, and origins are still compared in `where`. Explicit families
(`pipeline[ListFamily](...)`) and the existing descriptors stay supported.
The public API gains six descriptors.

#### Probe results

These were prototyped in a copy of the library, with library callables over
symbolic `V`:

- **The descriptors' own `Compatible`:** without the clause rewrite, only
  `map` worked. The generated clauses for `flat_map`, `filter`,
  `filter_map` and `traverse` were not implied by their descriptors'
  `Compatible`, and Mojo reported "lacking evidence". Those clauses check
  `conforms_to(Self.I, …)` and name the element through `Self.I` rather
  than the downcast.
- **With the rewrite:** all six wrappers compiled and ran, both from source
  and from a precompiled package, over List, Optional, Deque, NonEmptyList
  and plain values. A NonEmptyList filter returns a List.
- **Rejection:** an unsupported stage (filtering an `Int`) is rejected at the
  wrapper's call, with "constraint declared here evaluated to False,
  expected 'FilterOf[V, P].Compatible'".
- **Existing tests:** every runtime test (143) and every compile-fail fixture
  (151) that calls one of these stages passed unchanged with the rewritten
  clauses.
- **Two-stage wrappers:** they cannot be written yet. The wrapper must raise
  one error type, and Mojo does not accept `MapOf[V, F].Error == Never` in
  `where` as evidence for the earlier stage's raised type. So
  `FilterOf[MapOf[V, F].Out, P, MapOf[V, F].Family]` describes the second
  stage correctly, but the body does not compile. A generic wrapper covers
  one stage; chain wrappers in concrete code, or chain inside concrete code.
  Array needs `.elements()` before a wrapper can select its element family.

The former `piped(value)` chain has been removed in favor of `pipeline`; see
[removed surfaces](native-boundaries.md#removed-surfaces). It returned a
`Piped[T]` holding the value, and each `then(f)` applied one stage and returned
`Piped[R]`, so Mojo inferred every stage's types without a planner and without
a stage limit. Each `then` raised its stage's own error, with no common-error
check across the chain. Pipeline keeps the unlimited one-stage-per-call shape
and adds a selected error context.

## Composition

`flow(f^, g^, ...)` and `compose(..., g^, f^)` return one concrete type,
`Composition`, parameterized by its stages, their execution order and the arity
of the first-applied stage. It stores a native tuple of `Optional` components.
`Optional` lets a consuming call move each component out exactly once and gives
native cleanup on every error path, without partial tuple moves. The same
`_Plan` and stage traversal serve `pipe` and stored compositions; there is no
second loop and no fixed stage count. Plain functions arrive through the same
kind of fixed-arity overloads as in `pipe` (two to eight functions, the
first-applied one taking zero, one or two arguments) and are stored as
`_ThinFunction` components.

The first-applied stage may be a thunk, a unary or a binary; the composition
takes its arguments and implements `Thunk`, `Unary` or `Binary` accordingly.
Every later stage is unary. A composition has exactly the receiver modes its
components allow:

| Call | Components allowed |
|---|---|
| `chain(...)`, `chain.call(...)` | Shared components only |
| `chain.call_mut(...)` | Shared or mutable components |
| `chain^.call_once(...)` | Any components; each runs at most once |

State persists between calls. A composition is copyable only when every
component is. `flow[T]()` gives `Identity[T]`; one component returns the original
callable unchanged, keeping every capability it had.

Mojo 1.1 cannot select a conformance from a `where` clause that inspects a
function type directly, so the arity is an explicit parameter of `Composition`,
computed once by `flow` and `compose`.

## Flip

`flip` has two forms. For a `Binary` value it returns `Flipped`, which calls the
target with its two arguments swapped and has the target's receiver modes. For a
plain function with two or more parameters it returns `FlippedFunction`, which
stores the function converted to a signature with two owned leading parameters
and a read pack for the rest, the same technique `partial` uses.

## Partial application

`partial(f, a0, ..., ak)` binds a positional prefix of a plain function (no
captures) and returns a `Partial`:

- **Target.** A plain function, raising or not. `E` is inferred and is `Never`
  for a non-raising target, so the partial is non-raising too.
- **Bound arguments.** Zero to eight, each copied once into the partial. Every
  call passes the target a fresh copy, so a bound parameter may be read or
  owned, and the stored values are never consumed or changed. A value that is
  not `Copyable` is rejected; it never silently becomes a borrow.
- **Remaining arguments.** Borrowed, never copied or moved. The remaining
  parameters must therefore be read parameters.
- **Results.** A result cannot refer to a per-call copy or to the stored values.
- **Integration.** `Partial` is `Copyable`. With zero, one or two remaining
  arguments it implements `Thunk`, `Unary` or `Binary`, so the algebra, effects
  and owned-argument iteration functions accept it directly.

Copying protects only as far as the bound values' copy semantics: copying a
shared handle still shares its referent.

### Representation

One struct holds the target and a native `Tuple` of bound values. At the
construction site the target is converted to the signature for its bound
count, for example

```text
def(var a0: A0, var a1: A1, *args: *Rs) raises E thin -> R
```

with every type inferred from the function. A call copies each bound value and
forwards the remaining arguments as one native pack: one native call, with no
binder, dictionary or callable box. At O3, `partial(scale, 3)(x)` compiles to the
same instructions as `scale(3, x)`. A client that uses `partial` builds cold in
about three seconds.

The finite signatures, invocation branches and factory overloads are generated
from one prefix-arity definition in `scripts/generate_partial.py`. It shares
native convention spelling with the other syntax generators and centralizes
the copy policy. Generated-source parity and the Mojo 1.2 runtime/rejection
suite cover all supported bound counts and the retained ownership contract.

### Why the limits exist

The limits follow directly from Mojo 1.1.0 (8189361e), checked against the
compiler and the `mojo/v1.1.0` standard library source:

| Mojo 1.1 behavior | Consequence |
|---|---|
| A stored value can precede a forwarded pack only through its own declared parameter: "concatenating unpacked positional arguments is not supported". A `Tuple` cannot be unpacked into a call, a signature has one variadic pack, and `VariadicPack` has no public constructor. | Each bound count needs its own spelled signature and overload, so the count is capped at eight. |
| A stored function cannot be re-typed to take more leading parameters. | Nested partials cannot be flattened, so they are rejected. |
| Converting a function to a signature that passes a read parameter in an **owned** pack hands the target a dangling value when the type is not `ImplicitlyCopyable` (a `List` arrives with the right length and wrong contents). A read pack is correct for every type. | Remaining arguments travel as a read pack, so remaining parameters must be read. |
| Keyword packs are homogeneous, cannot be forwarded into named parameters, and function parameter names are not reflected. | No keyword binding. |
| A capturing closure does not convert to a pack-typed signature, and a generic struct cannot conform to an inferable function-type trait. | Targets are plain functions; `Partial` joins library functions through `Thunk`/`Unary`/`Binary`. |
| A pack-typed function and a fixed-arity function have different calling conventions, so `rebind` between them is rejected. Rebinding between two pack-typed signatures that agree at instantiation works. | `Partial.call` reuses the pack-typed function by rebinding to the one- or two-element pack type. |

A native closure expresses everything `partial` does not: keyword binding,
reordering, skipping or binding more than eight arguments, owned or `mut`
remaining parameters, capturing targets and building on another partial. Its
capture list copies bound values, and it keeps the target's defaults and exact
error type:

```text
var base = 2
def basetwo(text: String) raises {base} -> Int:
    return atol(text, base=base)
```

The library could remove these restrictions if Mojo gains the corresponding
native support. Pack concatenation or a public pack constructor would remove
the argument cap and allow nested partials to be flattened. Correct owned-pack
conversion would allow owned remaining parameters, and heterogeneous keyword
packs forwarded into named parameters would allow keyword binding.

## Pipeline combinators

`Pipeline` and `Iter` expose `map`, `filter` and `fold_left`. `Iter` forwards to
the canonical iterator operations, which `fp.iteration` also exports for direct
calls. Pipeline delegates mapping and filtering to algebra families; its fold
uses iteration. There are no
operation objects, runtime registries or dispatch tokens.

### Container-preserving map

`Pipeline.map(f)` maps these native containers. List, Optional, Result, Deque,
LinkedList and NonEmptyList are inferred; `.elements()` selects Array elements, and
`pipeline_values(dictionary^)` selects Dict and StringDict values:

| Input | Output | Retained context |
|---|---|---|
| `List[A]` | `List[B]` | Element order |
| `Array[A, N]` | `Array[B, N]` | Length and order |
| `Deque[A]` | `Deque[B]` | Order, maximum length, capacity and shrink settings |
| `LinkedList[A]` | `LinkedList[B]` | Element order |
| `Dict[K, A, H]` | `Dict[K, B, H]` | Keys, insertion order and hasher |
| `StringDict[A]` | `StringDict[B]` | String keys and native hasher |
| `Optional[A]` | `Optional[B]` | Presence or absence |
| `Result[A, E]` | `Result[B, E]` | The stored error, unchanged |

Built-in maps run during the method call, consume their container and move
payloads into the callback in native order. Native callbacks are borrowed;
library callback values are consumed. Collections require repeatable callbacks;
Optional and Result also accept consuming callbacks. Empty containers and
absent or failed carriers skip calls. A raised error stops mapping, retains its
exact type and destroys the unconsumed source and partial output. `StopIteration`
raised by a callback is an error, not source exhaustion. Result errors remain data.

The adapters live in `src/fp/algebra/collections.mojo`, separate from pipeline
syntax. Existing List, Optional and Result instances remain their canonical
owners. Identity traversal and collection construction share `_map_accumulate`
and its existing `_Accumulate` rules; algebra operations adapt native callbacks
through `_map_native`.

Mojo's native receiver constraints infer array lengths, key types and hashers.
Dict and StringDict do not expose their value parameter through a trait, so
private adapters specialize on the payload type inferred at that boundary.
They are implementation dictionaries, not public element-fixed Functor families.
No reflection into native storage layouts is used for type inference.

Array mapping consumes the input with a local owning cursor. The
[Mojo 1.3 Array constructor](https://github.com/modular/modular/blob/mojo/v1.3.0/Mojo/stdlib/std/collections/array.mojo#L544-L594)
calls the producer in index order and destroys the initialized prefix on
failure. Each call moves the next input into the same repeatable receiver.
The cursor destroys any remaining inputs. Keeping the cursor in place
avoids both intermediate lists and the premature destruction observed
when moving the native owning Array iterator. Drop-count tests cover
success and partial failure.

Deque's private settings and StringDict's native Dict field are isolated in
`fp._internal.native_collections`. Mojo 1.2 has no public settings getters or
whole-storage StringDict conversion. See the versioned
[native storage boundary](native-boundaries.md#private-standard-library-spellings)
for the public alternatives and replacement criteria.

For custom containers, `.map[I](f)` uses the public `Functor` instance `I`.
Its associated output and error types and its evaluation behavior are preserved;
a deferred family may retain the native callback borrow. Use `as_unary(f^)` to
transfer an owned callback into such a result. Generic code forwarding a native
callback uses an explicit family; raising forwarding also names `E=E`. This
avoids Mojo 1.1's inability to prove the inferred container equality through a
generic native callback. Concrete calls retain `.map(f)`.

There is no automatic map for Set, BinaryHeap, OptionalReg or Counter: arbitrary
output types do not preserve their element constraints or collision semantics.
Span, tuples, strings, ranges and iterators also need a different contract.
An explicit family can supply one; otherwise choose lazy `iterated` mapping.

### Container-preserving filter

`Pipeline.filter(predicate)` runs immediately for List, Deque, LinkedList, Dict,
StringDict and Optional, returning the same concrete container type. The
predicate borrows each candidate once in native order and returns Bool.
Accepted values move unchanged; rejected values are destroyed before the next
candidate is tested. Dictionaries test values and retain accepted keys,
insertion order and hasher. Deques retain their bound and storage policy.
Empty inputs skip calls, and no matches produces an empty carrier.

Native callbacks are borrowed for the operation. Repeatable library predicates
are consumed and prefer their mutable receiver, falling back to shared access. A predicate cannot consume or mutate its input. Raised errors
retain their exact types, stop further calls, and destroy the remaining input
and partial output. Callback StopIteration remains a failure. Payload origins
are checked at admission and preserved in the result. Filtering takes O(n)
predicate calls and up to O(n) output storage, or O(1) for Optional; it need
not preserve a list's allocated capacity.

The public `Filterable` contract is independent of Functor. Native families
implement both where appropriate; ListFamily and OptionalFamily own their
selection methods. `.filter[I](predicate)` and `fp.algebra.filter[I]` use the
same family, including third-party and deferred carriers. A deferred result
may change concrete type and retain a native callback's borrow. An owned
library predicate transfers its state into that result; `mut_ref` instead retains
the original callback's mutable origin. Generic native forwarding
uses an explicit family; raising forwarding also names `E=E`.

`_Negated` retains shared and mutable receiver capabilities and delegates
invocation to the corresponding public borrowing dispatcher. `_Select` does
the same when adapting a borrowed predicate to an owned Optional result.
`_filter_decision` owns inversion, `_selected` owns payload retention, and
family traversal remains unchanged. Owned state is neither copied per element
nor hidden behind shared interior mutation.

`algebra.filtering` owns the selection rule: a borrowed predicate turns an
owned payload into a present or absent Optional, and `_Keep` forwards accepted
payloads to the existing accumulator. `_map_accumulate` remains the one traversal
loop; collection construction and insertion in `algebra.collections` are shared
with map. Dictionary filtering projects entries onto their values and reinserts
accepted entries through the same insertion rule. Native borrowing callback
invocation has one owner in `callables.native`.

Array cannot express arbitrary removal while keeping its fixed length. Result
needs an explicit rejection error. They support map but have no automatic
filter. Set, heaps, Counter, OptionalReg, tuples, strings, ranges, spans and
iterators also have no automatic pipeline filter in this version; choose an
explicit family or lazy iteration. Nothing silently becomes a List.

### Evaluation and migration

`Pipeline.get()` only extracts its stored value. Built-in container mapping and
filtering have already run; explicit families retain their evaluation semantics.
`Iter.map` and `Iter.filter` construct lazy iterators and require non-raising
callbacks. Folds consume their sources immediately; Pipeline wraps the accumulator
and Iter returns it directly.

Use `iterated(source).map(f)` or `iterated(source).filter(p)` for deferred
iteration. For eager work, pass a supported container to `pipeline`: eager
`pipeline(values^).filter(p).map(f)` needs no intermediate collection call.
Direct `fp.iteration.map` and `filter` are lazy.

### Ordinary functions and fluent syntax

The public surface consists of ordinary functions and named forwarding methods.
The compiler infers the intermediate iterator types at each method call;
`then(function)` remains a whole-value transformation. A new iterator operation
can add fluent methods while reusing its canonical implementation, without
introducing a token type and token-specific `then` signatures.

The operation-token prototype supported `.then(map, function)` to work around
Mojo 1.1's rejection of overloaded generic functions as runtime stage arguments.
Making the tokens callable also worked, but added another set of signatures and
a dependency from iterator chains back to the operation package. Named methods
preserve lambda-free pipelines with fewer layers. The native functions in
`fp.iteration` retain their signatures and ownership contracts.

Migrate prototype calls as follows:

| Prototype spelling | Current spelling |
|---|---|
| `.then(map, function)` | `.map(function)` |
| `.then(filter, predicate)` | `.filter(predicate)` |
| `.then(fold_left, step, initial)` | `.fold_left(step, initial)` |
| `.then[E=E](fold_left, step, initial)` | `.fold_left[E=E](step, initial)` |

`MapOperation`, `FilterOperation` and `FoldLeftOperation` are removed. The names
`map`, `filter` and `fold_left` in `fp.iteration` are ordinary
functions. The experimental `.then(function, arguments...)` overloads are also
removed; `then` accepts one callable receiving the whole value. Bind arguments
in a named helper or native closure, or use `partial` when its copying and
borrowing contract fits.

A future stream keeps its own advancement and error contract through an
explicit Functor family. Iterator syntax does not introduce a second algebra
protocol.

### Derived combinators

`Pipeline[I, V, E]` carries its family as a type parameter. `.then()` can change
an ordinary struct into a container and later into a scalar; each stage infers
the native family of its result. Arbitrary structs use Identity and do not
acquire collection semantics. Generic code selects a
family explicitly when native container inference is unavailable.

Derived combinators reuse the existing capabilities. `filter_not` adapts a
borrowing predicate and delegates to `Filterable.filter`, so a family gains it
without implementing another traversal. `callables._predicates` owns predicate
inversion; `algebra.filtering` selects the predicate adapter and invokes the
family once, retaining its associated result and error types. Filterable stays
independent of Functor. `FunctorFilter` adds a separate `filter_map` primitive
that can change payload type and discard absent Optional results; `compact`
passes identity to it. The built-in filtering implementations also delegate
through this selection path with `_Select`, while custom Filterable families
remain independent and need no migration.

`callables._transforms` owns constant mapping, equality replacement, tuple
construction and borrowed observation. Both Pipeline and Iter reuse these rules.
The observation adapters borrow the payload, then move it unchanged or pair it
with the result. Native lazy observation uses a MutableUnary adapter so that
owned capture updates survive O3; the existing map iterator admits that private
adapter through the canonical repeatable-callable invocation path. The public
lazy map callback contract remains unchanged.

Terminal rules live in `iteration.reductions`. `fold_map` supplies monoidal
accumulation to `_map_accumulate`; `find_map` uses an Optional accumulator that
stops being live after its first present result. Extrema accumulate a value and
its computed key, replacing it only on a strict improvement. These operations
reuse the existing pull, error and cleanup loop. Sum uses private native Int and
SIMD monoids; vector widths use Mojo's SIMDLength parameter, preserving native
inference without a numeric type registry.

Native dictionary terminals share one extraction boundary in
`algebra.collections`. An internal terminal object exposes a generic `run`
method, letting that boundary call it while the dictionary's borrowed entry
iterator is still alive. This preserves the view's native origin and consumes
values without allocating a second collection. StringDict delegates through
its Dict storage. Array terminals that transfer the cursor to another
owner still use `iteration._advance._buffer_owned` and buffer O(N) moved
elements before the terminal runs.

Fluent `flat_map`, `flatten`, `traverse` and `sequence` delegate to the existing
Monad and Traversable operations. Iter traversal is a terminal into the target
Applicative's carrier of a List. There is no new implementation of effect
sequencing or short-circuit behavior.

Pipeline's native forwarding signatures come from `scripts/generate_context.py`;
`scripts/generate_combinator_syntax.py` shares terminal signatures between
direct calls and the fluent forms. The generated methods check receiver type
and origins and delegate; they contain no traversal, callback invocation or
collection construction. Explicit families handle custom containers, including
deferred results. Adding a native carrier requires its primitive capability
adapters and family inference, not new per-carrier methods.

Iterator filtering uses the same Boolean decision rule and the existing
private filter iterator, with a compile-time polarity parameter.
`FilterNotIterator` names that specialization without adding storage. Native
lazy callbacks remain owned and invoked through mutable access; eager native
callbacks remain borrowed in place. A read-only adapter around an owned mutable
native callback loses capture updates at O3 on Mojo 1.1, so the lazy
boundary applies the decision after the existing invocation helper. The
iterator loop, fusion, ownership and cleanup remain shared with filter.

This separation follows Cats' generic capability operations and
[fluent syntax](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/syntax/functorFilter.scala).
Cats derives
[`filterNot` in `FunctorFilter`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/FunctorFilter.scala).
The tested Mojo 1.1 generic forwarding and overloaded family-selection
encodings could not recover native container parameters. A combined constraint
also failed to infer a Dict's key and non-default hasher. The removed Piped
surface therefore generated per-carrier native signatures. Pipeline instead
carries the family as a type parameter selected once at construction, and
`pipeline_values` selects dictionary values explicitly.

## Kleisli composition

`kleisli[I](f)` owns a function from an owned input to an `I` carrier.
`then(g)` adapts `g` to a carrier-level stage through `I.flat_map`; `map(g)`
uses `I.map`. `compose` prepends a bind stage and `contramap` prepends an
ordinary stage. These adapters feed the existing `Composition` engine and its
stage planner. Families retain their canonical execution, branching, cleanup
and error rules. Error adaptation shared with Reader and State lives in
`algebra._adapt`. Retained mutable callback views share the callable-layer
implementation already used by algebra and transformer effects.

The stored program describes three callable representations: owned callbacks,
shared receiver references, and mutable receiver references. Each representation
is composed by the same engine. The associated output and native error types
can depend on the receiver origin: a deferred family may retain its callback.
`call_once` implements `OnceUnary`; the origin-dependent `call` and `call_mut`
methods cannot themselves satisfy a protocol with one fixed `Out` type.

The private callable view protocol binds that origin when a callback enters
`map`, `flat_map` or traversal. The resulting pointer view implements ordinary
`Unary`, so existing operations own and invoke it. Callers write `.map(chain)`;
the adapter allocates no heap storage and copies no callback state. Eager
operations release the view on return unless an output retains it. Lazy
iterators and deferred outputs keep its native origin. Native container
signatures recover their payload types at admission and then delegate to the
same family operations. The generator owns these signatures across containers.

Shared references use the whole chain origin. Mutable representations need
disjoint origins for the program's left and right callbacks. Mojo 1.1's public
origin API has no field-projection constructor, so the representation names four
native `#lit.origin.field` projections for the stored fields. Safe
`Pointer(to=field)` construction checks each projection against the actual
field; no origin cast or untracked reference is used. A generic composition
boundary separates the two callback types before deriving their effect-stage
types, avoiding a spurious alias through an input type's embedded origin.
These are pinned native-signature boundaries, confined to the representation.

Native borrow rules govern retained references. They reject moving a
noncopyable chain while a result still uses it and reject simultaneous aliased
mutable arguments. Merely holding two deferred references need not be an error;
sequential use follows Mojo's own access rules. The library adds no separate
borrow checker. Result carrier identity is checked at signature admission by
`algebra._admission`, also used by traversal and conditional operations, because
late body assertions alone can lose stored-error origin distinctions.

ReaderT and Kleisli share family primitives but keep different inputs: ReaderT
borrows its environment, while this Kleisli consumes the value passed to each
call. Their distinct native ownership contracts remain explicit.
