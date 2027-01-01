"""Render human-readable, scannable API reference pages from docs/api.json.

Follows the Spellbound Mojo API documentation layout:
- Core types first (in logical importance order), with compact 3-column method
  tables and at most one collapsed overload drawer per type.
- Key (Tier 1) functions with clean conceptual signatures and structured docs.
- Task-grouped function tables (Tier 2/3) with automatic fallback so no public
  export is ever dropped.
- Clean signatures with zero private compiler plumbing, `Self.` qualifiers, or
  ubiquitous Mojo trait noise.
- Stable `#Symbol` and `#Type.method` anchors, prefixed section IDs to avoid
  collisions with prose headings, and concise right-hand page TOCs.
"""
from __future__ import annotations

import html
import re
import textwrap

from api_docs import balanced_end, parse_signature, split_items, top_level
from module_layout import split_public_name

WIDTH = 80
SECTIONS = ('Limitations',)
PACKAGE_PAGE_STEM = {'control': 'control-flow'}


def package_page_stem(package: str) -> str:
    """Markdown/URL stem under `reference/` for a public package."""
    return PACKAGE_PAGE_STEM.get(package, package)

_DUNDERS = frozenset({
    '__init__', '__call__', '__iter__', '__next__', '__len__', '__bool__',
    '__eq__', '__ne__', '__str__', '__repr__', '__moveinit__', '__copyinit__',
    '__del__', '__getitem__', '__setitem__',
})

_PRIVATE_TOKEN = re.compile(r'(?<![\w.])_[A-Za-z][A-Za-z0-9_]*')
_UBIQUITOUS_BOUND = re.compile(
    r'\s*:\s*(?:(?:Movable|Copyable|ImplicitlyCopyable|Defaultable|Deinitable|AnyType)'
    r'(?:\s*&\s*(?:Movable|Copyable|ImplicitlyCopyable|Defaultable|Deinitable|AnyType))*)'
    r'(?=\s*[,\]=])'
)
_UBIQUITOUS_TRAITS = frozenset({
    'AnyType', 'Deinitable', 'Movable', 'Defaultable', '__Enum',
})
_INFERRED_TYPE_VARS = frozenset({
    'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N',
    'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
    'a', 'b', 'c', 'e', 'f', 'g', 'h', 'k', 'm', 'n', 'o', 'p', 'q', 'r', 's', 't',
})

# Targeted replacements for private compiler adapter names in displayed types.
_PRIVATE_REPLACEMENTS = (
    (re.compile(r'_Args[A-Z]+\[[^\]]*\]'), 'CaptureArgs'),
    (re.compile(r'_Args[A-Z]+\b'), 'CaptureArgs'),
    (re.compile(r'_Source\[[^\]]*\]'), 'Iterable'),
    (re.compile(r'_FoldSource\[[^\]]*\]'), 'Iterable'),
    (re.compile(r'_RunLengths\[(\w+), [^\]]+\]'), r'Iterator[Tuple[\1, Int]]'),
    (re.compile(r'_SourceFamily\[[^\]]*\]'), 'Family'),
    (re.compile(r'_InferredApplicative\[[^\]]*\]'), 'Target'),
    (re.compile(r'_InferredParallel\[[^\]]*\]'), 'ParallelFamily'),
    (re.compile(r'_NativeFamily\[[^\]]*\]'), 'Family'),
    (re.compile(r'_NativeOwnedArg\b'), 'Value'),
    (re.compile(r'_NativeUnaryRef\b'), 'UnaryFn'),
    (re.compile(r'_NativeBorrowRef\b'), 'BorrowFn'),
    (re.compile(r'_NativeBorrow\b'), 'BorrowFn'),
    (re.compile(r'_NativeBinary\b'), 'BinaryFn'),
    (re.compile(r'_NativeThunkRef\b'), 'ThunkFn'),
    (re.compile(r'_NativeThunk\b'), 'ThunkFn'),
    (re.compile(r'_Thin\d*F\b'), 'Fn'),
    (re.compile(r'_UnaryViewable\b'), 'Unary'),
    (re.compile(r'_BinaryViewable\b'), 'Binary'),
    (re.compile(r'_BorrowViewable\b'), 'BorrowCallable'),
    (re.compile(r'_CommonError\[[^\]]*\]'), 'Error'),
    (re.compile(r'_EntryError\[[^\]]*\]'), 'Error'),
    (re.compile(r'_FoldError\[[^\]]*\]'), 'Error'),
    (re.compile(r'_Error\d+\[[^\]]*\]'), 'Error'),
    (re.compile(r'_Result\d+\[[^\]]*\]'), 'Out'),
    (re.compile(r'_Failure\[[^\]]*\]'), 'Error'),
    (re.compile(r'_Success\[[^\]]*\]'), 'Value'),
    (re.compile(r'_ListErrors\[[^\]]*\]'), 'Errors'),
    (re.compile(r'_FoldElement\[[^\]]*\]'), 'Element'),
    (re.compile(r'_CanonicalMonoid\[[^\]]*\]'), 'Monoid'),
    (re.compile(r'_CanonicalEffectMonoid\[[^\]]*\]'), 'Monoid'),
    (re.compile(r'_SIMDSum\[[^\]]*\]'), 'SIMD'),
    (re.compile(r'_ParOf\[[^\]]*\]'), 'ParallelFamily'),
    (re.compile(r'_Binding\[[^\]]*\]'), 'Family'),
    (re.compile(r'_Combining\[[^\]]*\]'), 'Family'),
    (re.compile(r'_Recovery\[[^\]]*\]'), 'Family'),
    (re.compile(r'_MappingErrors\[[^\]]*\]'), 'Family'),
    (re.compile(r'_Filtering\[[^\]]*\]'), 'Family'),
    (re.compile(r'_Traversing\[[^\]]*\]'), 'Family'),
    (re.compile(r'_Ensuring\[[^\]]*\]'), 'Family'),
    (re.compile(r'_Recovering\[[^\]]*\]'), 'Family'),
    (re.compile(r'_Observe\[[^\]]*\]'), 'Family'),
    (re.compile(r'_Discard\[[^\]]*\]'), 'Family'),
    (re.compile(r'_LocalCapability\[[^\]]*\]'), 'Local'),
    (re.compile(r'_CensorCapability\[[^\]]*\]'), 'Censor'),
    (re.compile(r'_ScopedFactory\[[^\]]*\]'), 'Factory'),
    (re.compile(r'_Continuation\[[^\]]*\]'), 'Out'),
    (re.compile(r'\._get_owned_interior\[[^\]]*\]'), ''),
)

# Readable conceptual signatures for heavily overloaded dispatchers and Tier 1 APIs.
CONCEPTUAL_SIGNATURES = {
    'functions.pipeline': 'pipeline(value)  |  pipeline[Family](value)',
    'functions.pipe': 'pipe(value, f1, f2, ..., fn) raises -> Out',
    'functions.flow': 'flow(f1, f2, ..., fn) -> Composition',
    'functions.compose': 'compose(fn, ..., f2, f1) -> Composition',
    'functions.partial': 'partial(function, arg1, ..., argk) -> Partial',
    'functions.kleisli': 'kleisli[Family](function) -> Kleisli',
    'functions.flip': 'flip(function) -> Flipped',
    'functions.first': 'first(function) -> MappedPair',
    'functions.second': 'second(function) -> MappedPair',
    'functions.split': 'split(left, right) -> Split',
    'functions.merge': 'merge(left, right) -> Merge',
    'functions.tupled': 'tupled(function) -> Tupled',
    'functions.untupled': 'untupled(function) -> Untupled',
    'matching.match': 'match(subject, clause0, clause1, ..., *, context=...) raises -> Out',
    'matching.rewrite': 'rewrite(node, rule0, ...) raises -> Node[F]  |  rewrite(owned_node^, rule0, ...) raises -> OwnedNode[F]',
    'matching.when': 'when[guard, action]',
    'matching.when_owned': 'when_owned[guard, action]',
    'callables.as_unary': 'as_unary(function) -> NativeUnary',
    'callables.as_binary': 'as_binary(function) -> NativeBinary',
    'callables.call_once': 'call_once(callable, arg) raises -> Out',
    'callables.call_repeated': 'call_repeated(callable, arg) raises -> Out',
    'control.while_loop': 'while_loop(cond_fun, body_fun, init_val) raises -> Carry',
    'control.while_loop_mut': 'while_loop_mut(cond_fun, body_fun, init_val) raises -> Carry',
    'control.fori_loop': 'fori_loop(lower, upper, body_fun, init_val) raises -> Carry',
    'control.fori_loop_mut': 'fori_loop_mut(lower, upper, body_fun, init_val) raises -> Carry',
    'control.scan': 'scan(f, init, xs, *, length=None, reverse=False) raises ScanError -> (Carry, List[Out])',
    'algebra.map': 'map(value, f) raises -> Out',
    'algebra.flat_map': 'flat_map(value, f) raises -> Out',
    'algebra.filter': 'filter[Family](carrier, predicate) raises -> Out',
    'algebra.filter_not': 'filter_not[Family](carrier, predicate) raises -> Out',
    'algebra.filter_map': 'filter_map[Family](carrier, f) raises -> Out',
    'algebra.traverse': 'traverse[Target, Source](source, f) raises -> Out',
    'algebra.par_traverse': 'par_traverse(source, f) raises -> Out',
    'algebra.par_traverse_n': 'par_traverse_n(limit, source, f) raises -> Out',
    'algebra.par_traverse_void_n': 'par_traverse_void_n(limit, source, f) raises -> IO[NoneType, E]',
    'algebra.tail_rec_m': 'tail_rec_m[Family](initial, step) raises -> Family[Out]',
    'algebra.if_effect': 'if_effect[Family](condition, on_true, on_false) raises -> Family[Out]',
    'algebra.get_or_else_effect': 'get_or_else_effect[Family](carrier, fallback) raises -> Family[Out]',
    'algebra.or_else_absent': 'or_else_absent[Family](carrier, fallback) raises -> Family[Out]',
    'arrays.indexed': 'indexed() -> Plan  |  indexed(items) -> Indexed',
    'iteration.iterated': 'iterated(source) -> Iter',
    'iteration.fold': 'fold(source, consumer)  |  fold(source, first, second, ...)',
    'iteration.accumulating': 'accumulating(seed, step) -> Fold',
    'iteration.group_by': 'group_by(key, make_consumer) -> Fold',
    'iteration.sum': 'sum(source)  |  sum()  |  sum[dtype, size]()',
    'iteration.fold_left': 'fold_left(iterator, initial, step) raises -> Acc',
    'iteration.fold_until': 'fold_until(iterator, initial, step) raises -> ControlFlow[BreakValue, Acc]',
    'iteration.reduce': 'reduce(iterator, step) raises -> Element',
    'iteration.map_accumulate': 'map_accumulate(source, initial, function) raises -> (Acc, List[Out])',
    'iteration.traverse': 'traverse(source, function) raises -> Out',
    'iteration.par_traverse': 'par_traverse[Parallel](source, f) raises -> Parallel[List[Out]]',
    'effects.delay': 'delay[E](function) -> IO',
    'effects.run_io': 'run_io(program)  |  run_io(program, token)',
    'effects.resource': 'resource[E](acquire, release) -> Resource[T, E]',
    'effects.resource_io': 'resource_io(acquire, release) -> IOResource[T, E]',
    'effects.fold_outcome': 'fold_outcome(outcome, on_success, on_failure, on_cancel) raises -> Out',
    'effects.guarantee': 'guarantee(program, finalizer) -> IO[T, E]',
    'effects.guarantee_case': 'guarantee_case(program, finalizer) -> IO',
    'effects.asks': 'asks[Family](project) -> Effect[Out]',
    'effects.inspect': 'inspect[Family](project) -> Effect[Out]',
    'effects.scoped_io': 'scoped_io(action) -> ScopedIO',
    'effects.async_runtime.run': 'run(program)  |  run(program, token)  |  run(program, config)  |  run(program, token, config)',
}

# Better standalone summaries when source overload #0 is a narrow degenerate case.
SUMMARY_OVERRIDES = {
    'functions.pipe': 'Pass a value through up to eight functions from left to right, inferring every intermediate type.',
    'functions.flow': 'Compose functions left to right (`f1`, then `f2`, ...) into a reusable callable.',
    'functions.compose': 'Compose functions right to left (`f1`, then `f2`, ...) into a reusable callable.',
    'functions.partial': 'Bind leading positional arguments of a plain function to create a reusable callable.',
    'functions.split': 'Apply two functions to the same input and return their results as a pair.',
    'functions.merge': 'Apply two functions to the elements of a pair and return the transformed pair.',
    'functions.tupled': 'Adapt a multi-argument function to accept a single tuple argument.',
    'functions.untupled': 'Adapt a tuple-taking function to accept separate positional arguments.',
    'matching.match': 'Exhaustively match one to three values against constructor clauses, with optional guards and context.',
    'matching.rewrite': 'Apply bottom-up rewrite rules to an immutable `Node[F]` or uniquely-owned `OwnedNode[F]` value.',
    'matching.when': 'Attach a boolean guard predicate to a match or rewrite clause.',
    'matching.when_owned': 'Attach a borrowing boolean guard predicate to a consuming `OwnedNode[F]` rewrite clause.',
    'callables.as_unary': 'Wrap a native function or closure as a reusable `NativeUnary` callable.',
    'callables.as_binary': 'Wrap a plain binary function or thin pointer for reuse.',
}

# Per-package layout: Core types (dedicated ###), compact type tables,
# Key functions (dedicated ###), and task-grouped function tables.
PACKAGE_LAYOUT = {
    'functions': {
        'core_types': ['Pipeline', 'Partial', 'Composition', 'Kleisli', 'Identity'],
        'type_groups': [
            ('Supporting types & contracts', [
                'Flipped', 'FlippedFunction', 'MappedPair', 'Tupled', 'Untupled',
                'Split', 'Merge', 'OrElseContract', 'RedeemContract', 'RedeemWithContract',
            ]),
        ],
        'key_functions': ['pipeline', 'pipe', 'flow', 'compose', 'partial', 'kleisli'],
        'function_groups': [
            ('Adapting & combining functions', [
                'flip', 'identity', 'first', 'second', 'split', 'merge', 'tupled', 'untupled',
            ]),
        ],
    },
    'data': {
        'core_types': ['Result', 'Capture', 'NonEmptyList', 'Ior', 'ControlFlow'],
        'type_groups': [
            ('Constructors & variants', ['Ok', 'Err', 'Left', 'Right', 'Both', 'Continue', 'Break']),
        ],
        'key_functions': ['ok', 'err', 'raise_on_err', 'collect_results'],
        'function_groups': [],
    },
    'arrays': {
        'core_types': ['Plan', 'Indexed', 'Selection'],
        'type_groups': [
            ('Execution & inspection', ['Executor', 'Report', 'Backend', 'Exclusion']),
            ('Terminal requests', ['Count', 'Compact', 'Dense', 'Reduction', 'Prefix', 'Scan']),
            ('Shared bindings, jobs & stages', ['Expression', 'ArrayBinding', 'ArrayJob', 'ParallelMonoid', 'Above', 'AtLeast']),
        ],
        'key_functions': ['indexed'],
        'function_groups': [
            ('Execution & stage builders', ['run', 'prepare', 'stage', 'scan']),
            ('Built-in elementwise operations', [
                'add', 'subtract', 'multiply', 'square', 'square_root',
                'absolute', 'convert', 'positive_quotient',
            ]),
        ],
    },
    'iteration': {
        'core_types': ['Iter', 'Fold'],
        'type_groups': [
            ('Buffering policies & errors', [
                'Unbounded', 'BoundedFail', 'BufferCapacityError', 'BufferLimitExceeded',
                'EmptyReductionError', 'ReductionStepError', 'ReductionError',
            ]),
            ('Iterator adapter aliases', [
                'MapIterator', 'IndexedMapIterator', 'FilterIterator', 'FilterNotIterator',
                'FilterMapIterator', 'FlatMapIterator', 'TakeWhileIterator', 'DropWhileIterator',
                'ScanIterator', 'ScanMapIterator', 'ZipWithIterator', 'PadZipIterator',
                'AlignIterator', 'AlignWithIterator', 'PartitionBranches', 'PartitionMapBranches',
                'UnzipBranches',
            ]),
        ],
        'key_functions': ['iterated', 'fold', 'sum', 'accumulating', 'group_by', 'fold_left', 'fold_until', 'reduce', 'traverse', 'map_accumulate'],
        'function_groups': [
            ('Transforming & mapping', [
                'map', 'map_with_index', 'flat_map', 'flatten', 'fill', 'replace',
                'void', 'tuple_left', 'tuple_right', 'pair_with', 'tap_each',
            ]),
            ('Filtering & slicing', [
                'filter', 'filter_not', 'filter_map', 'compact', 'take_while', 'drop_while',
            ]),
            ('Splitting, zipping & aligning', [
                'partition', 'partition_map', 'unzip', 'zip_with', 'pad_zip', 'align', 'align_with',
            ]),
            ('Folding, scanning & reducing', [
                'scan_left', 'scan_map', 'run_lengths', 'collect_fold', 'fold_map', 'combine_all',
                'combine_all_optional', 'combine_non_empty', 'reduce_optional',
                'reduce_map', 'reduce_non_empty', 'sum_by',
            ]),
            ('Searching & querying', [
                'find', 'find_map', 'any', 'all', 'contains', 'count', 'count_where',
                'first', 'last', 'is_empty', 'minimum', 'maximum', 'min_by', 'max_by',
                'minimum_by_non_empty', 'maximum_by_non_empty',
            ]),
            ('Collecting & side effects', ['collect_list', 'to_non_empty_list', 'for_each']),
            ('Effectful traversals & queries', [
                'sequence', 'traverse_tap', 'traverse_void', 'sequence_void',
                'traverse_filter', 'sequence_filter', 'filter_effect',
                'flat_traverse', 'flat_sequence', 'par_traverse', 'par_sequence',
                'par_traverse_void', 'fold_effect', 'fold_map_effect',
                'any_effect', 'all_effect', 'find_effect', 'find_map_effect',
            ]),
        ],
    },
    'control': {
        'core_types': ['ScanError', 'ScanLengthError', 'ScanStepError'],
        'type_groups': [],
        'key_functions': ['while_loop', 'fori_loop', 'scan'],
        'function_groups': [
            ('In-place mutable loops', ['while_loop_mut', 'fori_loop_mut']),
        ],
    },
    'adt': {
        'core_types': ['Choice', 'Node', 'OwnedNode', 'Cases', 'Data', 'Indirect', 'Owned', 'GraphScratch'],
        'type_groups': [
            ('Structural & reclamation protocols', [
                'Value', 'SumView', 'CaseList', 'InductiveUnion', 'MutInductiveUnion',
                'ConsumableInductive', 'LayeredInductive', 'ChildHandle', 'MutChildHandle',
                'OwnedChildHandle', 'Identifiable', 'Reclaimable', 'ReclaimQueue',
            ]),
            ('Visitors, handlers & graph views', [
                'BorrowVisitor', 'FoldHandler', 'StatefulFoldHandler',
                'MutVisitor', 'MutRewriteHandler', 'ConsumeFoldHandler',
                'GraphView', 'GraphVisitor', 'GraphFoldHandler',
            ]),
        ],
        'key_functions': ['bottom_up_fold', 'borrowed_visit', 'dag_fold', 'dag_visit', 'structural_eq', 'structural_hash'],
        'function_groups': [
            ('Memoized & stateful traversals', [
                'bottom_up_fold_mut', 'bottom_up_fold_memoized', 'bottom_up_fold_memoized_mut',
                'borrowed_visit_memoized', 'stateful_fold', 'stateful_fold_mut',
                'stateful_fold_memoized', 'stateful_fold_memoized_mut',
                'dag_fold_memoized', 'dag_visit_memoized',
            ]),
            ('Unique-ownership mutation & consuming folds', [
                'mut_visit', 'mut_rewrite', 'consume_fold', 'consume_fold_mut', 'freeze', 'to_owned',
            ]),
        ],
    },
    'matching': {
        'core_types': ['Next', 'Guarded'],
        'type_groups': [
            ('Consuming guard types', ['GuardedMove']),
        ],
        'key_functions': ['match', 'rewrite', 'when'],
        'function_groups': [
            ('Consuming rewrite guards', ['when_owned']),
        ],
    },
    'algebra': {
        'core_types': ['Functor', 'Applicative', 'Monad', 'Traversable', 'ApplicativeError', 'Semigroup', 'Monoid'],
        'type_groups': [
            ('Additional typeclass traits', [
                'Filterable', 'FunctorFilter', 'ErrorMapping', 'ErrorRecovery', 'Parallel', 'RebindingFunctor',
            ]),
            ('Standard container & effect families', [
                'FamilyOf', 'IdentityFamily', 'OptionalFamily', 'ResultFamily',
                'ValidationFamily', 'Accumulate', 'ListFamily', 'NonEmptyListFamily',
                'ArrayFamily', 'DequeFamily', 'LinkedListFamily', 'IorFamily', 'IorValidationFamily',
            ]),
            ('Built-in monoids & semigroups', [
                'IntSumMonoid', 'IntProductMonoid', 'SIMDSumMonoid', 'BoolAllMonoid',
                'BoolAnyMonoid', 'StringMonoid', 'ListMonoid', 'DictMonoid',
                'OptionalMonoid', 'ProductMonoid', 'NonEmptyListSemigroup',
            ]),
        ],
        'key_functions': ['map', 'flat_map', 'traverse', 'par_traverse', 'par_traverse_n', 'tail_rec_m', 'if_effect'],
        'function_groups': [
            ('Constructing, filtering & flattening', [
                'pure', 'fail', 'flatten', 'filter', 'filter_not', 'filter_map', 'compact',
            ]),
            ('Combining & parallel traversal', [
                'ap', 'map2', 'map2_lazy', 'product', 'product_l', 'product_r',
                'sequence', 'par_sequence', 'par_sequence_n', 'par_traverse_void_n',
            ]),
            ('Absence & monoids', ['or_else_absent', 'get_or_else_effect', 'empty', 'combine']),
        ],
    },
    'algebra.contracts': {
        'core_types': [],
        'type_groups': [
            ('Mapping & filtering contracts', [
                'MapContract', 'FilterContract', 'FilterMapContract', 'FillContract',
                'VoidContract', 'TupleLeftContract', 'TupleRightContract',
            ]),
            ('Sequencing & combining contracts', [
                'BindContract', 'ApContract', 'CombineContract', 'Map2Contract',
                'ProductContract', 'ProductLeftContract', 'ProductRightContract',
                'FlatTapContract', 'FlatPairWithContract', 'BeforeContract', 'FollowedByContract',
                'IfContract', 'TailRecContract',
            ]),
            ('Traversal contracts', [
                'TraverseContract', 'TraverseTapContract', 'TraverseFilterContract',
                'FlatTraverseContract', 'FilterEffectContract',
            ]),
            ('Error handling & absence contracts', [
                'AbsenceContract', 'AttemptContract', 'RecoverContract', 'RecoverIfContract',
                'OrElseIfContract', 'MapErrContract', 'MapBothContract',
                'TapErrContract', 'FlatTapErrContract', 'EnsureContract', 'AttemptTapContract',
            ]),
            ('Fold & query contracts', [
                'FoldContract', 'FoldMapContract', 'FindContract', 'FindMapContract',
                'AnyContract', 'AllContract',
            ]),
        ],
        'key_functions': [],
        'function_groups': [],
    },
    'callables': {
        'core_types': ['NativeUnary', 'NativeBinary', 'NativeBorrow', 'SharedRef', 'MutableRef', 'BinarySignature', 'BorrowSignature'],
        'type_groups': [
            ('Callable traits', [
                'Unary', 'MutableUnary', 'OnceUnary',
                'Binary', 'MutableBinary', 'OnceBinary',
                'Thunk', 'MutableThunk', 'OnceThunk',
                'BorrowCallable', 'BorrowMutableCallable', 'BorrowOnceCallable',
            ]),
            ('Contracts & repeatability aliases', [
                'CallContract', 'UnaryContract', 'BinaryContract', 'ThunkContract',
                'BorrowCallContract', 'BorrowCallCompatible',
                'RepeatableUnary', 'RepeatableBinary', 'RepeatableThunk', 'RepeatableBorrow',
            ]),
        ],
        'key_functions': ['as_unary', 'as_binary', 'mut_ref', 'shared_ref'],
        'function_groups': [
            ('Low-level invocation helpers', [
                'call_once', 'call_repeated', 'invoke_borrowed',
                'invoke_borrowed_once', 'invoke_borrowed_repeated',
            ]),
        ],
    },
    'effects': {
        'core_types': [
            'SyncIO', 'Outcome', 'EffectFailure', 'ExitCase',
            'Resource', 'IOResource', 'CancellationToken',
            'ReaderT', 'StateT', 'WriterT',
        ],
        'type_groups': [
            ('Common effect & transformer aliases', [
                'IO', 'Reader', 'State', 'Writer', 'ResultT', 'OptionalT',
            ]),
            ('Coordination & runtime records', [
                'Fiber', 'Ref', 'Deferred', 'Queue', 'Semaphore',
                'Poll', 'IOContext', 'Interruption', 'Permit', 'WriterValue',
            ]),
            ('Capability traits (MTL)', [
                'Ask', 'Local', 'Stateful', 'Tell', 'Listen', 'Censor',
                'Raise', 'Defer', 'Cancel', 'Spawn', 'Concurrent', 'Temporal',
                'Timing', 'Blocking', 'EvalOn', 'Project', 'ThreadTransferable',
                'ReaderFamily', 'StateFamily', 'WriterFamily', 'ReaderAction', 'StateAction', 'ScopedIO',
            ]),
            ('Lifted capability adapters', [
                'LiftAsk', 'LiftLocal', 'LiftStateful', 'LiftTell', 'LiftListen', 'LiftCensor',
                'LiftRaise', 'LiftDefer', 'LiftCancel', 'LiftSpawn', 'LiftConcurrent',
                'LiftTemporal', 'LiftTiming', 'LiftBlocking', 'LiftEvalOn', 'LiftProject',
            ]),
            ('Generic wrapper contracts', [
                'DelayContract', 'FoldOutcomeContract', 'GuaranteeCaseContract', 'IOContract',
                'IOResourceContract', 'IOResourceCaseContract', 'IOResourceFullContract',
                'ResourceContract', 'RunStateContract', 'RunValueContract',
                'TellContract', 'WriterLogContract', 'WriterValueContract',
            ]),
        ],
        'key_functions': ['delay', 'run_io', 'resource', 'resource_io', 'fold_outcome', 'guarantee', 'guarantee_case'],
        'function_groups': [
            ('Reader, State & Writer operations', [
                'ask', 'asks', 'local', 'get', 'put', 'modify', 'inspect',
                'tell', 'listen', 'censor', 'writer', 'action', 'lift',
                'run', 'run_value', 'run_state', 'run_log',
            ]),
            ('IO construction, cancellation & finalization', [
                'defer', 'canceled', 'raise_error', 'capture_io',
                'on_cancel', 'uncancelable', 'uncancelable_with', 'restore', 'scoped_io',
            ]),
            ('Resource scopes', [
                'pure_resource', 'eval_resource', 'lift_resource', 'use_resource',
                'resource_io_case', 'resource_io_full', 'resource_io_case_full',
            ]),
            ('Capability-level concurrency, refs & timing', [
                'start', 'start_on', 'unsafe_start', 'background', 'background_on',
                'join', 'cancel', 'cede', 'never',
                'make_ref', 'get_ref', 'set_ref', 'update_ref', 'modify_ref',
                'make_deferred', 'get_deferred', 'complete_deferred',
                'sleep', 'sleep_io', 'delay_by', 'and_wait',
                'timeout', 'timeout_to', 'timeout_after',
                'monotonic', 'real_time', 'timed',
                'blocking', 'interruptible', 'eval_on', 'execution_context',
                'assert_thread_transferable',
            ]),
        ],
    },
    'effects.async_runtime': {
        'core_types': [
            'IO', 'Fiber', 'Resource', 'Supervisor', 'Runtime', 'Driver', 'TestControl',
            'Ref', 'Deferred', 'Queue', 'Semaphore', 'Duration', 'BlockingPool',
        ],
        'type_groups': [
            ('Execution, scheduling & inspection', [
                'IORuntimeConfig', 'Profile', 'ExecutionContext',
                'Progress', 'Background', 'Poll', 'Completion',
                'ScheduleTrace', 'FiberInfo', 'FiberStatus',
            ]),
            ('Time, racing & errors', [
                'Clock', 'Instant', 'SystemTime', 'RaceWinner',
                'RaceResult', 'RacePairResult', 'OSError',
            ]),
            ('Typeclass families', ['Async', 'AsyncPar']),
        ],
        'key_functions': ['run'],
        'function_groups': [],
    },
    'effects.async_runtime.protocols': {
        'core_types': ['Machine', 'ScopedMachine', 'CleanupMachine', 'Step', 'Wait', 'Signal', 'Context'],
        'type_groups': [],
        'key_functions': ['await_readable', 'await_writable'],
        'function_groups': [],
    },
}

# Task-grouped method organization for large flagship structs.
METHOD_GROUPS = {
    'functions.Pipeline': [
        ('Configuration & whole-value stages', ['raising', 'elements', 'then', 'tap', 'get']),
        ('Transforming & filtering', [
            'map', 'flat_map', 'flatten', 'filter', 'filter_not', 'filter_map', 'compact',
            'fill', 'replace', 'void', 'tuple_left', 'tuple_right', 'pair_with', 'tap_each',
        ]),
        ('Combining & parallel validation', [
            'ap', 'map2', 'map_n', 'product', 'product_l', 'product_r', 'product_n',
            'accumulate_errors', 'par_map_n', 'par_product_n', 'par_traverse', 'par_sequence',
        ]),
        ('Sequencing & conditionals', ['flat_tap', 'flat_pair_with', 'before', 'followed_by', 'if_effect']),
        ('Error handling & recovery', [
            'map_err', 'map_both', 'recover', 'recover_if', 'or_else', 'or_else_if',
            'handle_error_with', 'ensure', 'redeem', 'redeem_with',
            'tap_err', 'flat_tap_err', 'attempt', 'attempt_tap', 'swap', 'to_result',
        ]),
        ('Traversals', [
            'traverse', 'sequence', 'traverse_tap', 'traverse_void', 'sequence_void',
            'traverse_filter', 'sequence_filter', 'filter_effect', 'flat_traverse', 'flat_sequence',
        ]),
        ('Folds, reductions & queries', [
            'fold_left', 'fold_until', 'reduce_optional', 'fold_map', 'combine_all',
            'sum', 'sum_by', 'min_by', 'max_by', 'find_map',
            'fold_effect', 'fold_map_effect', 'combine_all_effect', 'sum_effect', 'sum_by_effect',
            'any_effect', 'all_effect', 'find_effect', 'find_map_effect',
        ]),
        ('Effect execution & capabilities', [
            'run', 'run_value', 'run_state', 'run_log', 'run_io',
            'guarantee', 'guarantee_case', 'on_cancel', 'local', 'listen', 'censor',
        ]),
        ('Value terminals', ['fold', 'fold_owned', 'value_or', 'get_or', 'get_or_else', 'raise_on_err', 'to_optional']),
    ],
    'data.Result': [
        ('Constructing & inspecting', ['__init__', 'is_ok', 'is_err', 'swap']),
        ('Transforming & sequencing', [
            'map', 'flat_map', 'flatten', 'fill', 'void', 'tuple_left', 'tuple_right',
            'flat_tap', 'flat_pair_with', 'before', 'followed_by',
        ]),
        ('Error handling & recovery', [
            'map_err', 'map_both', 'recover', 'recover_if', 'or_else', 'or_else_if',
            'ensure', 'redeem', 'redeem_with', 'tap_err', 'flat_tap_err', 'attempt_tap',
        ]),
        ('Extracting values', [
            'get', 'get_or', 'get_or_else', 'value_or', 'raise_on_err', 'to_optional',
            'fold', 'fold_owned', 'fold_once', 'fold_owned_once',
        ]),
    ],
    'iteration.Iter': [
        ('Transforming & mapping', [
            'map', 'map_with_index', 'flat_map', 'flatten', 'fill', 'replace', 'void',
            'tuple_left', 'tuple_right', 'pair_with', 'tap_each', 'enumerate',
        ]),
        ('Filtering & slicing', [
            'filter', 'filter_not', 'filter_map', 'compact', 'take', 'drop', 'take_while', 'drop_while',
        ]),
        ('Combining, zipping & splitting', [
            'chain', 'zip', 'zip_with', 'pad_zip', 'align', 'align_with',
            'partition', 'partition_map', 'unzip',
        ]),
        ('Sequencing & scanning', ['scan_left', 'scan_map', 'run_lengths', 'flat_tap', 'flat_pair_with', 'before', 'followed_by']),
        ('Folding & reducing', [
            'fold_left', 'fold_until', 'collect_fold', 'map_accumulate',
            'fold_map', 'combine_all', 'combine_all_optional', 'combine_non_empty',
            'reduce', 'reduce_optional', 'reduce_map', 'reduce_non_empty', 'sum_by',
        ]),
        ('Searching & querying', [
            'find', 'find_map', 'any', 'all', 'contains', 'count', 'count_where',
            'first', 'last', 'is_empty', 'min_by', 'max_by',
            'minimum_by_non_empty', 'maximum_by_non_empty', 'bounds',
        ]),
        ('Collecting & side effects', ['to_list', 'to_non_empty_list', 'for_each']),
        ('Effectful traversals & queries', [
            'traverse', 'sequence', 'traverse_tap', 'traverse_void', 'sequence_void',
            'traverse_filter', 'sequence_filter', 'filter_effect', 'flat_traverse', 'flat_sequence',
            'par_traverse', 'par_sequence', 'par_traverse_void',
            'fold_effect', 'fold_map_effect', 'any_effect', 'all_effect', 'find_effect', 'find_map_effect',
        ]),
    ],
    'effects.async_runtime.IO': [
        ('Constructing IO programs', ['pure', 'delay', 'defer', 'raise_error', 'canceled', 'never', 'unit', 'eval_io', 'lift']),
        ('Sequencing & transforming', ['map', 'flat_map', 'void', 'as_value', 'product', 'product_l', 'product_r']),
        ('Error handling & finalization', [
            'attempt', 'handle_error_with', 'recover', 'guarantee', 'guarantee_case', 'on_cancel',
            'uncancelable', 'restore',
        ]),
        ('Concurrency, fibers & racing', [
            'start', 'start_on', 'background', 'background_on', 'both', 'race', 'race_pair', 'race_first', 'cede',
        ]),
        ('Timing & timeouts', ['sleep', 'delay_by', 'and_wait', 'timeout', 'timeout_to', 'timeout_after', 'monotonic', 'real_time', 'timed']),
        ('Blocking, callbacks & pools', ['blocking', 'interruptible', 'eval_on', 'execution_context', 'async', 'async_']),
    ],
}


def plain(text: str) -> str:
    """Remove `Self.` qualifiers so types read naturally inside a struct."""
    return text.replace('Self.', '')


def type_name(text: str) -> str:
    """Normalize ubiquitous trait ordering and strip `Self.`."""
    text = plain(text)
    return 'Movable & Deinitable' if text == 'Deinitable & Movable' else text


def _collapse_contract_projections(text: str) -> str:
    """Replace balanced `*Contract[...].(Error|Out|Family)` and `X._Private[...]` cleanly."""
    out = text
    # Balanced `*Contract[...].Member`
    pat = re.compile(r'\b[A-Za-z_]\w*Contract\[')
    while True:
        m = pat.search(out)
        if not m:
            break
        try:
            end = balanced_end(out, m.end() - 1)
        except ValueError:
            break
        member = re.match(r'\.(Error|Out|Family|Outcome)\b', out[end:])
        if member:
            repl = member.group(1)
            out = out[:m.start()] + repl + out[end + len(member.group(0)):]
        else:
            out = out[:m.start()] + 'Contract' + out[end:]

    # Replace `X._Private[...]` member projections with `Out`
    priv_member = re.compile(r'\b[A-Za-z]\w*\._[A-Za-z]\w*')
    while True:
        m = priv_member.search(out)
        if not m:
            break
        end = m.end()
        if end < len(out) and out[end] == '[':
            try:
                end = balanced_end(out, end)
            except ValueError:
                pass
        # Keep chaining `.Out` / `.Error`
        tail = re.match(r'\.[A-Za-z_]\w*', out[end:])
        if tail:
            end += len(tail.group(0))
        out = out[:m.start()] + 'Out' + out[end:]
    return out


def _strip_private_calls(text: str) -> str:
    """Replace any remaining `_Private[...]` or `_Private` tokens safely."""
    out = _collapse_contract_projections(text)
    for pat, repl in _PRIVATE_REPLACEMENTS:
        out = pat.sub(repl, out)
    out = _collapse_contract_projections(out)

    # Simplify `downcast[expr, Trait]` -> `Trait` when expr has private helpers.
    while 'downcast[' in out:
        idx = out.find('downcast[')
        try:
            end = balanced_end(out, idx + len('downcast'))
        except ValueError:
            break
        inner = out[idx + len('downcast['):end - 1]
        parts = split_items(inner)
        replacement = parts[-1].strip() if len(parts) >= 2 and not _PRIVATE_TOKEN.search(parts[-1]) else 'Family'
        # Consume trailing `.Member` on downcast[...] if present
        member = re.match(r'\.[A-Za-z_]\w*', out[end:])
        if member:
            end += len(member.group(0))
        out = out[:idx] + replacement + out[end:]

    # Replace remaining `_Private[...]` calls with `Value`.
    while True:
        match = _PRIVATE_TOKEN.search(out)
        if not match:
            break
        tok = match.group(0)
        if tok in _DUNDERS:
            break
        start, end = match.span()
        if end < len(out) and out[end] == '[':
            try:
                end = balanced_end(out, end)
            except ValueError:
                pass
        member = re.match(r'\.[A-Za-z_]\w*', out[end:])
        if member:
            end += len(member.group(0))
        out = out[:start] + 'Value' + out[end:]
    return out


def public_type(text: str) -> str:
    """Return a clean, public-only type expression (never leaks private helpers)."""
    if not text:
        return ''
    text = type_name(text)
    if text in ('Movable & Deinitable', 'Deinitable & Movable', 'AnyType', 'Deinitable', 'Movable'):
        return ''
    text = _strip_private_calls(text)
    text = re.sub(r'\b[A-Z]\.(?:Failure|Error|BindError|MapError)\b', 'Error', text)
    text = re.sub(r'\s*&\s*(?:Movable|Deinitable|AnyType)\b', '', text)
    text = re.sub(r'\b(?:Movable|Deinitable|AnyType)\s*&\s*', '', text)
    text = re.sub(r'\s+', ' ', text).strip()
    return text


def _clean_param_list(params_raw: str, compact: bool) -> list[str]:
    items = split_items(params_raw)
    has_slash = '//' in items
    if compact and has_slash:
        items = items[items.index('//') + 1:]
    cleaned = []
    for item in items:
        if item == '//':
            if not compact:
                cleaned.append('//')
            continue
        if '__disambiguate' in item:
            continue
        item = plain(item)
        item = _UBIQUITOUS_BOUND.sub('', item)
        # Split top-level ` = ` first, then `:` on the left-hand side.
        eq = top_level(item, ' = ')
        lhs = item[:eq].strip() if eq >= 0 else item.strip()
        default_part = item[eq + 3:].strip() if eq >= 0 else ''
        name_part, sep, kind_part = lhs.partition(':')
        name_clean = name_part.strip().replace('`', '')
        kind_part = kind_part.strip()

        has_private_default = bool(
            default_part and (
                _PRIVATE_TOKEN.search(default_part)
                or 'downcast[' in default_part
                or 'Contract[' in default_part
            )
        )
        # In compact mode, omit pure compiler-inferred type/error helper params.
        if compact:
            if name_clean.lstrip('*') in _INFERRED_TYPE_VARS and not sep and (not default_part or has_private_default):
                continue
            if not has_slash and name_clean.lstrip('*') in _INFERRED_TYPE_VARS and not default_part:
                continue
            if default_part == '_InferError':
                continue

        kind_clean = public_type(kind_part) if sep else ''
        if default_part:
            default_clean = 'auto' if has_private_default else public_type(default_part)
            if kind_clean:
                entry = f'{name_clean}: {kind_clean} = {default_clean}'
            else:
                entry = f'{name_clean} = {default_clean}'
        else:
            entry = f'{name_clean}: {kind_clean}' if kind_clean else name_clean
        cleaned.append(entry)
    while cleaned and cleaned[0] == '//':
        cleaned.pop(0)
    while cleaned and cleaned[-1] == '//':
        cleaned.pop()
    return cleaned


def _clean_arg_list(args_raw: str, drop_self: bool, compact: bool) -> list[str]:
    cleaned = []
    for item in split_items(args_raw):
        if item in ('*', '/'):
            cleaned.append(item)
            continue
        if '__disambiguate' in item:
            continue
        if drop_self and re.match(r'^(?:(?:var|mut|deinit|out|ref(?:\[[^\]]*\])?)\s+)?self\b', item):
            continue
        item = plain(item)
        head, sep, rest = item.partition(':')
        head = head.strip().replace('`', '')
        if not sep:
            cleaned.append(head)
            continue
        eq = top_level(rest, ' = ')
        if eq >= 0:
            kind_part, default_part = rest[:eq].strip(), rest[eq + 3:].strip()
            if _PRIVATE_TOKEN.search(default_part) or 'downcast[' in default_part:
                default_clean = '...'
            else:
                default_clean = plain(default_part)
        else:
            kind_part, default_clean = rest.strip(), ''
        kind_clean = public_type(kind_part)
        # In compact table rows, shorten verbose `def(...) thin -> ...` types.
        if compact and kind_clean.startswith('def(') and len(kind_clean) > 28:
            kind_clean = 'Fn'
        if compact and len(kind_clean) > 36 and '[' in kind_clean:
            outer = kind_clean.split('[', 1)[0]
            kind_clean = f'{outer}[...]'
        # Drop `var ` noise only when keeping signature concise? Actually `var` / `mut` convey ownership!
        # Keep `mut` and `var` for clarity, drop `read` / `imm`.
        head = re.sub(r'^(?:read|imm)\s+', '', head)
        out = f'{head}: {kind_clean}' if kind_clean else head
        if default_clean:
            out += f' = {default_clean}'
        cleaned.append(out)
    return cleaned


def _clean_where(where_raw: str) -> str:
    """Keep only user-meaningful `where` predicates; drop private/dispatch guards."""
    clauses = re.split(r'\s+and\s+', where_raw.strip())
    kept = []
    for c in clauses:
        if (_PRIVATE_TOKEN.search(c) or 'conforms_to(' in c or 'Contract[' in c
                or 'downcast[' in c or '.Compatible' in c or '.Out' in c or '.Arg' in c):
            continue
        kept.append(plain(c))
    return ' and '.join(kept)


def _clean_type_header(text: str) -> str:
    """Clean a `struct`, `trait`, or `comptime` header for display."""
    text = plain(_UBIQUITOUS_BOUND.sub('', text))
    m = re.match(r'^(struct|trait|comptime)\s+`?(\w+)`?', text)
    if not m:
        return public_type(text)
    kw, name = m.group(1), m.group(2)
    rest = text[m.end():]
    if kw == 'comptime':
        # Clean alias RHS without leaking private helpers.
        eq = top_level(rest, ' = ')
        if eq < 0:
            eq = top_level(rest, '=')
        if eq >= 0:
            lhs = rest[:eq].strip()
            rhs = public_type(rest[eq + (3 if rest.startswith(' = ', eq) else 1):].strip())
            if lhs.startswith('['):
                end = balanced_end(lhs, 0)
                params = _clean_param_list(lhs[1:end - 1], compact=False)
                lhs = f'[{", ".join(params)}]' if params else ''
            return f'comptime {name}{lhs} = {rhs}' if rhs else f'comptime {name}{lhs}'
        return f'comptime {name}'
    params = ''
    if rest.startswith('['):
        end = balanced_end(rest, 0)
        p_items = _clean_param_list(rest[1:end - 1], compact=False)
        params = f'[{", ".join(p_items)}]' if p_items else ''
        rest = rest[end:]
    traits = ''
    if rest.startswith('('):
        end = balanced_end(rest, 0)
        t_items = []
        for t in split_items(rest[1:end - 1]):
            t_base = t.split(' where ', 1)[0].strip()
            if t_base in _UBIQUITOUS_TRAITS or t_base.startswith('_') or _PRIVATE_TOKEN.search(t_base):
                continue
            t_items.append(t_base)
        if t_items:
            traits = f'({", ".join(t_items)})'
    return f'{kw} {name}{params}{traits}'


def _wrap(open_: str, items: list[str], close: str) -> str:
    return open_ + '\n' + ''.join(f'    {item},\n' for item in items) + close


def _fill(open_: str, items: list[str], close: str) -> str:
    return (open_ + '\n' + textwrap.fill(', '.join(items) + ',', WIDTH,
                                         initial_indent='    ', subsequent_indent='    ',
                                         break_on_hyphens=False) + '\n' + close)


def display_signature(text: str, *, compact: bool = False, drop_self: bool = False) -> str:
    """Clean a declaration signature, removing compiler plumbing and private helpers."""
    stripped = text.strip()
    if stripped.startswith(('struct ', 'trait ', 'comptime ')):
        out = _clean_type_header(stripped)
        if len(out) > WIDTH and '[' in out:
            head = out[:out.index('[')]
            end = balanced_end(out, out.index('['))
            return _fill(head + '[', split_items(out[out.index('[') + 1:end - 1]), ']') + out[end:]
        return out

    m = re.match(r'^def\s+`?(\w+)`?', stripped)
    if not m:
        return public_type(stripped)
    name = m.group(1)
    rest = stripped[m.end():]
    params: list[str] = []
    if rest.startswith('['):
        end = balanced_end(rest, 0)
        params = _clean_param_list(rest[1:end - 1], compact=compact)
        rest = rest[end:]
    args: list[str] = []
    if rest.startswith('('):
        end = balanced_end(rest, 0)
        args = _clean_arg_list(rest[1:end - 1], drop_self=drop_self or compact, compact=compact)
        rest = rest[end:]
    where_idx = top_level(rest, ' where ')
    head_tail = rest if where_idx < 0 else rest[:where_idx]
    where_clause = '' if (where_idx < 0 or compact) else _clean_where(rest[where_idx + 7:])

    arrow_idx = top_level(head_tail, ' -> ')
    ret_raw = head_tail[arrow_idx + 4:].strip() if arrow_idx >= 0 else ''
    raises_raw = (head_tail[:arrow_idx] if arrow_idx >= 0 else head_tail).strip()

    raises_str = ''
    if raises_raw.startswith('raises'):
        err = raises_raw[6:].strip()
        if err == 'Never':
            raises_str = ''
        elif not err or err == 'Error':
            raises_str = ' raises'
        else:
            err_clean = public_type(err)
            if not err_clean or err_clean in ('Error', 'Value') or len(err_clean) > 22:
                raises_str = ' raises'
            else:
                raises_str = f' raises {err_clean}'

    ret_clean = public_type(ret_raw) if ret_raw else ''
    if compact and len(ret_clean) > 36 and '[' in ret_clean:
        ret_clean = ret_clean.split('[', 1)[0] + '[...]'
    ret_str = f' -> {ret_clean}' if ret_clean and ret_clean != 'None' else ''

    prefix = '' if compact else 'def '
    p_str = f'[{", ".join(params)}]' if params else ''
    a_str = f'({", ".join(args)})'
    w_str = f' where {where_clause}' if where_clause else ''
    one_line = f'{prefix}{name}{p_str}{a_str}{raises_str}{ret_str}{w_str}'
    if compact or len(one_line) <= WIDTH:
        return one_line
    head = f'{prefix}{name}'
    if params and len(head + p_str) > WIDTH - 1:
        head = _fill(head + '[', params, ']')
    else:
        head += p_str
    return (_wrap(head + '(', args, ')') if args else head + '()') + raises_str + ret_str + w_str


def split_description(text: str) -> tuple[str, str]:
    """Split free prose and an indented `Limitations:` block."""
    body, limits, current = [], [], None
    for line in text.splitlines():
        if line.strip() in (s + ':' for s in SECTIONS):
            current = limits
            continue
        if current is limits and line and not line.startswith((' ', '\t')):
            current = None
        (limits if current is limits else body).append(line)
    return '\n'.join(body).strip(), textwrap.dedent('\n'.join(limits)).strip()


_PARAM_CALL = re.compile(r'(?<![`\[(])\b([A-Za-z]\w*\[[^\]\n]+\]\([^)\n]+\))')


def _clean_prose(text: str) -> str:
    """Clean `Self.`, leaked private identifiers, and unbackticked Mojo `[T](...)` calls."""
    if not text:
        return ''
    text = plain(text)
    text = _strip_private_calls(text)
    parts = re.split(r'(`[^`]*`)', text)
    return ''.join(p if i % 2 else _PARAM_CALL.sub(r'`\1`', p) for i, p in enumerate(parts))


def documented(overload: dict) -> bool:
    return bool(
        overload.get('example') or overload['description'] or overload['raises_doc']
        or (overload['returns'] or {}).get('doc')
        or any(p['description'] for p in overload['parameters'])
        or any(a['description'] for a in overload['args'])
    )


def primaries(overloads: list[dict]) -> list[dict]:
    """The overloads that carry full documentation, or the first."""
    chosen = [o for o in overloads if documented(o)]
    return chosen or overloads[:1]


def _best_primary(full_key: str, overloads: list[dict]) -> dict:
    """Pick the single broadest documented overload as the headline entry."""
    chosen = primaries(overloads)
    # An example identifies the canonical call even when a narrower overload
    # has a longer summary or more arguments.
    return max(chosen, key=lambda o: (
        bool(o.get('example')), bool(o['description']), len(o['args']), len(o['summary'])
    ))


def _summary_for(full_key: str, entry: dict) -> str:
    if full_key in SUMMARY_OVERRIDES:
        return SUMMARY_OVERRIDES[full_key]
    if entry['kind'] == 'function':
        best = _best_primary(full_key, entry.get('overloads', [{}]))
        return _clean_prose(best.get('summary', ''))
    return _clean_prose(entry.get('summary', ''))


def _md_escape_cell(text: str) -> str:
    return text.replace('|', '\\|').replace('\n', ' ').strip()


def _inline_md(text: str) -> str:
    """Render inline backtick code spans inside HTML summary elements safely."""
    escaped = html.escape(text.replace('\n', ' ').strip())
    return re.sub(r'`([^`]+)`', r'<code>\1</code>', escaped)


def _attr_search(*parts: str) -> str:
    joined = ' '.join(p.strip().lower() for p in parts if p and p.strip())
    return html.escape(re.sub(r'\s+', ' ', joined), quote=True)


def _slug(title: str) -> str:
    return re.sub(r'[^a-z0-9]+', '-', title.lower()).strip('-')


def _signature_block(text: str) -> list[str]:
    return ['<div class="api-signature" markdown="1">', '', '```mojo', text, '```', '', '</div>', '']


def _introduction(summary: str, entry: dict, example_of, *, include_summary: bool = True) -> list[str]:
    """Render the code verbatim. Only prose needs signature cleanup."""
    description, limits = split_description(entry.get('description', ''))
    out = []
    for text in ((summary, description) if include_summary else (description,)):
        if text:
            out += [_clean_prose(text), '']
    if example := entry.get('example'):
        path = example['path']
        link = example_of(path) if example_of else path
        out += ['**Example**', '', '```mojo', example['code'], '```', '',
                f'[Full program · `{path.rsplit("/", 1)[-1]}`]({link})', '']
    if limits:
        out += ['!!! note "Limitations"', '', textwrap.indent(_clean_prose(limits), '    '), '']
    return out


def _list_block(title: str, items: list, describe) -> list[str]:
    rendered = [r for item in items if (r := describe(item))]
    if not rendered:
        return []
    return [f'**{title}**', ''] + rendered + ['']


def _item(name: str, kind: str, description: str, note: str = '') -> str:
    if '__disambiguate' in name:
        return ''
    name = name.replace('`', '')
    label = ', '.join(part for part in (kind and f'`{kind}`', note) if part)
    desc = _clean_prose(description)
    return f'- **`{name}`**' + (f' ({label})' if label else '') + (f': {desc}' if desc else '')


def _parameter_item(p: dict) -> str:
    if p.get('inferred') and not p.get('description'):
        return ''
    if p['name'].startswith('_'):
        return ''
    return _item(('*' if p.get('variadic') else '') + p['name'],
                 public_type(p.get('type', '')), p.get('description', ''),
                 'inferred' if p.get('inferred') else '')


def _argument_item(a: dict) -> str:
    if a['name'].startswith('_'):
        return ''
    convention = a.get('convention', '')
    convention = convention if convention not in ('', 'read', 'imm') else ''
    t = public_type(a.get('type', ''))
    kind = (convention + ' ' + t).strip() if t else convention
    return _item(('*' if a.get('variadic') else '') + a['name'], kind, a.get('description', ''))


def _typed_line(kind: str, description: str) -> str:
    kind_c = public_type(kind)
    desc_c = _clean_prose(description)
    if kind_c in ('Value', 'Error') and desc_c:
        return desc_c
    return ': '.join(part for part in (kind_c and f'`{kind_c}`', desc_c) if part)


def _distinct_cleaned_overloads(overloads: list[dict], *, compact: bool, drop_self: bool, limit: int = 6) -> tuple[list[tuple[str, str]], int]:
    """Deduplicate overloads after signature cleaning; return (samples, total_count)."""
    seen: set[str] = set()
    unique: list[tuple[str, str]] = []
    for o in overloads:
        sig = display_signature(o['signature'], compact=compact, drop_self=drop_self)
        if sig in seen:
            continue
        seen.add(sig)
        unique.append((sig, _clean_prose(o.get('summary', ''))))
    return unique[:limit], len(overloads)


def _has_example(entry_or_overloads) -> bool:
    if isinstance(entry_or_overloads, list):
        return any('example' in o for o in entry_or_overloads)
    return 'example' in entry_or_overloads or any('example' in o for o in entry_or_overloads.get('overloads', ()))


def heading(level: int, title: str, anchor: str, css_class: str = 'api-name') -> list[str]:
    cls = f' .{css_class}' if css_class else ''
    escaped = title.replace('_', '\\_')
    return [f'{"#" * level} `{escaped}` {{ #{anchor}{cls} }}' if css_class == 'api-name'
            else f'{"#" * level} {title} {{ #{anchor}{cls} }}', '']


def _callable_sections(primary: dict, example_of, *, summary: str = '', include_summary: bool = True) -> list[str]:
    """Render description, example, limitations, parameters, arguments, returns, and raises."""
    out = _introduction(summary, primary, example_of, include_summary=include_summary)
    explicit_params = [p for p in primary.get('parameters', []) if not p.get('inferred') and not p['name'].startswith('_')]
    out += _list_block('Parameters', explicit_params, _parameter_item)
    out += _list_block('Arguments', primary.get('args', []), _argument_item)
    returns = primary.get('returns')
    if returns and returns.get('type') not in ('', 'None'):
        line = _typed_line(returns['type'], returns.get('doc', ''))
        if line:
            out += ['**Returns**', '', line, '']
    if primary.get('raises'):
        line = _typed_line(primary.get('error', ''), primary.get('raises_doc', ''))
        if line:
            out += ['**Raises**', '', line, '']
    return out


def _additional_overloads_inline(overloads: list[dict], primary_sig: str, *, drop_self: bool, limit: int = 5) -> list[str]:
    """Render representative additional overloads inside an expanded API row."""
    distinct, total = _distinct_cleaned_overloads(overloads, compact=True, drop_self=drop_self, limit=limit + 1)
    others = [(sig, desc) for sig, desc in distinct if sig != primary_sig][:limit]
    if not others:
        return []
    out = ['**Additional overloads**', '']
    for sig, desc in others:
        if desc:
            out += [desc, '']
        out += ['```mojo', sig, '```', '']
    if total > len(others) + 1:
        out += [
            f'<p class="api-overload-note">Showing {len(others) + 1} representative forms out of {total} compiler overloads (native functions, closures, and library callables share the same contract).</p>',
            '',
        ]
    return out


def _key_function_markdown(full_key: str, name: str, overloads: list[dict], source: str, example_of) -> list[str]:
    """Render a Tier 1 flagship function with clean conceptual signature and concise sections."""
    primary = _best_primary(full_key, overloads)
    summary = SUMMARY_OVERRIDES.get(full_key, primary.get('summary', ''))
    conceptual = CONCEPTUAL_SIGNATURES.get(full_key)
    sig = conceptual or display_signature(primary['signature'])
    search_attr = _attr_search(name, full_key, summary)

    out = [
        f'<section class="api-entry" markdown="1" data-api-section data-api-name="{html.escape(name.lower(), quote=True)}" data-api-search="{search_attr}">',
        '',
        f'### `{name}` {{ #{name} .api-name }}',
        '',
    ]
    if source:
        out += [f'<p class="api-source" markdown="span">{source}</p>', '']
    out += _signature_block(sig)
    out += _callable_sections(primary, example_of, summary=summary, include_summary=True)

    # Add a single collapsed drawer only if there are genuinely distinct alternative forms.
    distinct, total = _distinct_cleaned_overloads(overloads, compact=True, drop_self=False, limit=6)
    if len(distinct) > 1:
        rows = '\n'.join(
            f'<p>{html.escape(s)}</p><pre><code>{html.escape(d)}</code></pre>'
            for d, s in distinct
        )
        note = ''
        if total > len(distinct):
            note = f'<p class="api-overload-note">Showing {len(distinct)} representative forms out of {total} compiler overloads (native functions, closures, and library callables share the same contract).</p>'
        out += [
            f'<details class="api-overloads"><summary>Call forms ({total} compiler overloads)</summary>',
            rows, note, '</details>', '',
        ]
    out += ['</section>', '']
    return out


def _expandable_method_table(type_name_: str, methods: list[tuple[str, list[dict]]], example_of) -> list[str]:
    """Render a click-to-expand `.api-table` of struct/trait methods."""
    out = [
        '<div class="api-table" markdown="1" data-api-table>',
        '<div class="api-table-head"><span>Method</span><span>Signature</span><span>Description</span></div>',
    ]
    for mname, overloads in methods:
        anchor_id = f'{type_name_}.{mname}'
        primary = _best_primary(anchor_id, overloads)
        compact_sig = display_signature(primary['signature'], compact=True, drop_self=True)
        full_sig = display_signature(primary['signature'], compact=False, drop_self=False)
        summary = _clean_prose(primary.get('summary', ''))
        total = len(overloads)
        ov_badge = f' <span class="api-ov-count">(+{total - 1} overload{"s" if total - 1 > 1 else ""})</span>' if total > 1 else ''
        ex_badge = '<span class="api-badge" title="Includes usage example">example</span>' if _has_example(overloads) else ''
        search_attr = _attr_search(type_name_, anchor_id, mname, compact_sig, summary)

        out += [
            f'<details class="api-row" id="{html.escape(anchor_id, quote=True)}" markdown="1" data-api-item data-api-name="{html.escape(mname.lower(), quote=True)}" data-api-search="{search_attr}">',
            f'<summary class="api-row-summary">'
            f'<span class="api-col-name"><code>{html.escape(mname)}</code>{ex_badge}</span>'
            f'<span class="api-col-sig"><code>{html.escape(compact_sig)}</code></span>'
            f'<span class="api-col-desc">{_inline_md(summary)}{ov_badge}</span>'
            f'</summary>',
            '<div class="api-row-body" markdown="1">',
            '',
        ]
        out += _signature_block(full_sig)
        out += _callable_sections(primary, example_of, include_summary=False)
        out += _additional_overloads_inline(overloads, compact_sig, drop_self=True)
        out += [f'<p class="api-row-meta" markdown="span">[Permalink](#{anchor_id})</p>', '', '</div>', '</details>']
    out += ['</div>', '']
    return out


def _ordered_methods(methods_dict: dict[str, list[dict]]) -> list[tuple[str, list[dict]]]:
    """Put `__init__` first, then alphabetical."""
    items = []
    if '__init__' in methods_dict:
        items.append(('__init__', methods_dict['__init__']))
    for name in sorted(methods_dict):
        if name != '__init__':
            items.append((name, methods_dict[name]))
    return items


def _type_details_blocks(entry: dict) -> list[str]:
    """Render type parameters, fields, public aliases, and traits for a struct/trait/alias."""
    out: list[str] = []
    explicit_params = [p for p in entry.get('parameters', []) if not p.get('inferred') and not p['name'].startswith('_')]
    out += _list_block('Parameters', explicit_params, _parameter_item)

    fields = [f for f in entry.get('fields', []) if not f['name'].startswith('_')]
    if fields:
        out += ['**Fields**', '', '| Field | Type | Description |', '|---|---|---|']
        for f in fields:
            ft = _md_escape_cell(public_type(f.get('type', '')))
            fd = _md_escape_cell(_clean_prose(f.get('description', '')))
            out.append(f'| `{f["name"]}` | `{ft}` | {fd} |' if ft else f'| `{f["name"]}` | | {fd} |')
        out.append('')

    skip_aliases = {'IteratorType', 'IteratorOwnedType', 'Element'}
    aliases = [a for a in entry.get('aliases', []) if not a['name'].startswith('_') and a['name'] not in skip_aliases]
    documented_aliases = [a for a in aliases if a.get('description')]
    if documented_aliases:
        label = 'Associated aliases' if entry['kind'] == 'trait' else 'Constants & aliases'
        out += [f'**{label}**', '', '| Name | Description |', '|---|---|']
        for a in documented_aliases:
            out.append(f'| `{a["name"]}` | {_md_escape_cell(_clean_prose(a.get("description", "")))} |')
        out.append('')

    names = [f'`{a["name"]}`' for a in aliases if not a.get('description')]
    if names:
        out += ['<details markdown="1"><summary>Additional aliases</summary>', '',
                ', '.join(names), '', '</details>', '']
    return out


def _core_type_markdown(full_key: str, name: str, entry: dict, source: str, example_of) -> list[str]:
    """Render a Core struct/trait/alias with expandable method tables."""
    methods_dict = entry.get('methods', {})
    search_attr = _attr_search(name, full_key, entry.get('summary', ''), ' '.join(sorted(methods_dict)))
    out = [
        f'<section class="api-entry" markdown="1" data-api-section data-api-name="{html.escape(name.lower(), quote=True)}" data-api-search="{search_attr}">',
        '',
        f'### `{name}` {{ #{name} .api-name }}',
        '',
    ]
    if source:
        out += [f'<p class="api-source" markdown="span">{source}</p>', '']
    out += _signature_block(display_signature(entry['signature']))
    out += _introduction(entry.get('summary', ''), entry, example_of)
    out += _type_details_blocks(entry)

    # Expandable methods table(s) — grouped for large flagship structs, flat for compact types
    if methods_dict:
        groups = METHOD_GROUPS.get(full_key)
        if groups:
            used: set[str] = set()
            for gtitle, gnames in groups:
                present = [(m, methods_dict[m]) for m in gnames if m in methods_dict]
                if not present:
                    continue
                used.update(m for m, _ in present)
                out += ['<div class="api-subgroup" markdown="1" data-api-subgroup>', '', f'#### {gtitle}', '']
                out += _expandable_method_table(name, present, example_of)
                out += ['</div>', '']
            remaining = [(m, methods_dict[m]) for m in sorted(methods_dict) if m not in used]
            if remaining:
                out += ['<div class="api-subgroup" markdown="1" data-api-subgroup>', '', '#### Other methods', '']
                out += _expandable_method_table(name, remaining, example_of)
                out += ['</div>', '']
        else:
            out += ['**Methods**', '']
            out += _expandable_method_table(name, _ordered_methods(methods_dict), example_of)

    # Clean Traits footer
    public_traits = [t for t in entry.get('traits', []) if not t.startswith('_') and t not in _UBIQUITOUS_TRAITS]
    if public_traits:
        out += ['<p class="api-traits"><strong>Implements:</strong> ' + ', '.join(f'<code>{html.escape(t)}</code>' for t in public_traits) + '</p>', '']

    out += ['</section>', '']
    return out


def _compact_type_table(title: str, package: str, names: list[str], own: dict[str, dict], source_of, example_of) -> list[str]:
    present = [(n, own[n]) for n in names if n in own]
    if not present:
        return []
    out = [
        '<section class="api-group" markdown="1" data-api-group>',
        '',
        f'### {title} {{ #api-{_slug(title)} }}',
        '',
        '<div class="api-table" markdown="1" data-api-table>',
        '<div class="api-table-head"><span>Name</span><span>Kind</span><span>Description</span></div>',
    ]
    for name, entry in present:
        summary = _clean_prose(entry.get('summary', ''))
        kind = entry['kind']
        methods_dict = entry.get('methods', {})
        method_note = f' <span class="api-ov-count">({len(methods_dict)} method{"s" if len(methods_dict) != 1 else ""})</span>' if methods_dict else ''
        ex_badge = '<span class="api-badge" title="Includes usage example">example</span>' if _has_example(entry) else ''
        search_attr = _attr_search(package, name, kind, summary, ' '.join(sorted(methods_dict)))

        out += [
            f'<details class="api-row" id="{html.escape(name, quote=True)}" markdown="1" data-api-item data-api-name="{html.escape(name.lower(), quote=True)}" data-api-search="{search_attr}">',
            f'<summary class="api-row-summary">'
            f'<span class="api-col-name"><code>{html.escape(name)}</code>{ex_badge}</span>'
            f'<span class="api-col-sig"><span class="api-kind">{html.escape(kind)}</span></span>'
            f'<span class="api-col-desc">{_inline_md(summary)}{method_note}</span>'
            f'</summary>',
            '<div class="api-row-body" markdown="1">',
            '',
        ]
        out += _signature_block(display_signature(entry['signature']))
        out += _introduction(summary, entry, example_of, include_summary=False)
        out += _type_details_blocks(entry)
        if methods_dict:
            out += ['**Methods**', '', '| Method | Signature | Description |', '|---|---|---|']
            for mname, ovs in _ordered_methods(methods_dict):
                primary = _best_primary(f'{name}.{mname}', ovs)
                msig = display_signature(primary['signature'], compact=True, drop_self=True)
                msum = _md_escape_cell(_clean_prose(primary.get('summary', '')))
                extra = f' *(+{len(ovs) - 1})*' if len(ovs) > 1 else ''
                anchor = f'<span id="{name}.{mname}" class="api-anchor"></span>'
                out.append(f'| {anchor}`{mname}` | `{_md_escape_cell(msig)}`{extra} | {msum} |')
            out.append('')
        public_traits = [t for t in entry.get('traits', []) if not t.startswith('_') and t not in _UBIQUITOUS_TRAITS]
        if public_traits:
            out += ['<p class="api-traits"><strong>Implements:</strong> ' + ', '.join(f'<code>{html.escape(t)}</code>' for t in public_traits) + '</p>', '']
        src_link = f' · Source: [`fp/{entry["provider"]}.mojo`]({source_of(entry["provider"])})' if source_of else ''
        out += [f'<p class="api-row-meta" markdown="span">[Permalink](#{name}){src_link}</p>', '', '</div>', '</details>']
    out += ['</div>', '', '</section>', '']
    return out


def _function_table(title: str, package: str, names: list[str], own: dict[str, dict], source_of, example_of) -> list[str]:
    present = [(n, own[n]) for n in names if n in own]
    if not present:
        return []
    out = [
        '<section class="api-group" markdown="1" data-api-group>',
        '',
        f'### {title} {{ #api-{_slug(title)} }}',
        '',
        '<div class="api-table" markdown="1" data-api-table>',
        '<div class="api-table-head"><span>Function</span><span>Signature</span><span>What it does</span></div>',
    ]
    for name, entry in present:
        full_key = f'{package}.{name}'
        overloads = entry['overloads']
        primary = _best_primary(full_key, overloads)
        compact_sig = CONCEPTUAL_SIGNATURES.get(full_key) or display_signature(primary['signature'], compact=True)
        full_sig = CONCEPTUAL_SIGNATURES.get(full_key) or display_signature(primary['signature'], compact=False)
        summary = _summary_for(full_key, entry)
        total = len(overloads)
        ov_badge = f' <span class="api-ov-count">(+{total - 1} overload{"s" if total - 1 > 1 else ""})</span>' if total > 1 else ''
        ex_badge = '<span class="api-badge" title="Includes usage example">example</span>' if _has_example(overloads) else ''
        search_attr = _attr_search(package, name, compact_sig, summary)

        out += [
            f'<details class="api-row" id="{html.escape(name, quote=True)}" markdown="1" data-api-item data-api-name="{html.escape(name.lower(), quote=True)}" data-api-search="{search_attr}">',
            f'<summary class="api-row-summary">'
            f'<span class="api-col-name"><code>{html.escape(name)}</code>{ex_badge}</span>'
            f'<span class="api-col-sig"><code>{html.escape(compact_sig)}</code></span>'
            f'<span class="api-col-desc">{_inline_md(summary)}{ov_badge}</span>'
            f'</summary>',
            '<div class="api-row-body" markdown="1">',
            '',
        ]
        out += _signature_block(full_sig)
        out += _callable_sections(primary, example_of, include_summary=False)
        out += _additional_overloads_inline(overloads, compact_sig, drop_self=False)
        src_link = f' · Source: [`fp/{entry["provider"]}.mojo`]({source_of(entry["provider"])})' if source_of else ''
        out += [f'<p class="api-row-meta" markdown="span">[Permalink](#{name}){src_link}</p>', '', '</div>', '</details>']
    out += ['</div>', '', '</section>', '']
    return out


def documentation_owners(api: dict) -> dict[str, str]:
    """Choose an existing public export for each declaration's reference entry."""
    groups: dict[tuple[str, str], list[str]] = {}
    for full, entry in api['entries'].items():
        package, name = split_public_name(full, api['packages'])
        groups.setdefault((entry['provider'], name), []).append(package)
    owners: dict[str, str] = {}
    for (provider, name), packages in groups.items():
        physical = provider.rsplit('/', 1)[0].replace('/', '.')
        owner = physical if physical in packages else min(packages)
        for package in packages:
            owners[package + '.' + name] = owner
    return owners


def api_index(api: dict) -> list[dict]:
    """Build the flat JSON symbol index for the global API Symbol Finder."""
    owners = documentation_owners(api)
    items: list[dict] = []
    for full, entry in sorted(api['entries'].items()):
        package, name = split_public_name(full, api['packages'])
        if owners[full] != package:
            continue
        stem = package_page_stem(package)
        if entry['kind'] == 'function':
            overloads = entry['overloads']
            primary = _best_primary(full, overloads)
            sig = CONCEPTUAL_SIGNATURES.get(full) or display_signature(primary['signature'], compact=True)
            items.append(dict(
                name=name,
                qualified=f'fp.{package}.{name}',
                package=package,
                kind='function',
                signature=sig,
                summary=_summary_for(full, entry),
                url=f'reference/{stem}/#{name}',
                hasExample=_has_example(overloads),
            ))
            continue

        sig = display_signature(entry['signature'])
        items.append(dict(
            name=name,
            qualified=f'fp.{package}.{name}',
            package=package,
            kind=entry['kind'],
            signature=sig,
            summary=_summary_for(full, entry),
            url=f'reference/{stem}/#{name}',
            hasExample=_has_example(entry),
        ))
        for mname, ovs in _ordered_methods(entry.get('methods', {})):
            primary = _best_primary(f'{name}.{mname}', ovs)
            msig = display_signature(primary['signature'], compact=True, drop_self=True)
            items.append(dict(
                name=f'{name}.{mname}',
                qualified=f'fp.{package}.{name}.{mname}',
                package=package,
                kind='method',
                signature=msig,
                summary=_clean_prose(primary.get('summary', '')),
                url=f'reference/{stem}/#{name}.{mname}',
                hasExample=_has_example(ovs),
            ))
    return items


def package_markdown(package: str, api: dict, page_of, source_of=None, example_of=None) -> str:
    """Render a package's generated API reference: Toolbar -> Core types -> Key functions -> Task tables."""
    entries = {
        split_public_name(full, api['packages'])[1]: entry
        for full, entry in api['entries'].items()
        if split_public_name(full, api['packages'])[0] == package
    }
    owners = documentation_owners(api)
    own = {name: e for name, e in entries.items() if owners[package + '.' + name] == package}
    reexports = {name: owners[package + '.' + name] for name in entries if name not in own}

    layout = PACKAGE_LAYOUT.get(package, {})
    core_type_names = [n for n in layout.get('core_types', []) if n in own and own[n]['kind'] != 'function']
    type_groups = layout.get('type_groups', [])
    key_func_names = [n for n in layout.get('key_functions', []) if n in own and own[n]['kind'] == 'function']
    func_groups = layout.get('function_groups', [])

    out: list[str] = [
        '<div class="api-toolbar" data-api-toolbar>',
        f'<input type="search" class="api-filter" placeholder="Filter symbols in fp.{package}…" aria-label="Filter symbols in fp.{package}" autocomplete="off">',
        '<span class="api-filter-count" aria-live="polite"></span>',
        '<button type="button" class="api-toggle-all" data-expanded="false">Expand all details</button>',
        '</div>',
        '',
    ]

    # 1. Core types (dedicated ### entries) + expandable supporting-type tables
    type_entries = {n: e for n, e in own.items() if e['kind'] != 'function'}
    used_types: set[str] = set()
    if type_entries:
        out += ['## Core types { #api-types }', '']
        if not core_type_names:
            out += ['Click any row to expand its signature, parameters, and methods.', '']
        for name in core_type_names:
            used_types.add(name)
            entry = own[name]
            src = f'Source: [`fp/{entry["provider"]}.mojo`]({source_of(entry["provider"])})' if source_of else ''
            out += _core_type_markdown(f'{package}.{name}', name, entry, src, example_of)
        for gtitle, gnames in type_groups:
            present = [n for n in gnames if n in type_entries and n not in used_types]
            used_types.update(present)
            out += _compact_type_table(gtitle, package, present, own, source_of, example_of)
        remaining_types = sorted(n for n in type_entries if n not in used_types)
        if remaining_types:
            out += _compact_type_table('Other types', package, remaining_types, own, source_of, example_of)

    # 2. Key functions (dedicated Tier 1 ### entries)
    func_entries = {n: e for n, e in own.items() if e['kind'] == 'function'}
    used_funcs: set[str] = set()
    if key_func_names:
        out += ['## Key functions { #api-key-functions }', '']
        for name in key_func_names:
            used_funcs.add(name)
            entry = own[name]
            src = f'Source: [`fp/{entry["provider"]}.mojo`]({source_of(entry["provider"])})' if source_of else ''
            out += _key_function_markdown(f'{package}.{name}', name, entry['overloads'], src, example_of)

    # 3. Task-grouped expandable function tables (with guaranteed fallback)
    remaining_before_tables = [n for n in func_entries if n not in used_funcs]
    if remaining_before_tables:
        out += [
            '## Function reference { #api-functions }', '',
            'Click any function row to expand its full signature, arguments, and additional call forms.', '',
        ]
        for gtitle, gnames in func_groups:
            present = [n for n in gnames if n in func_entries and n not in used_funcs]
            used_funcs.update(present)
            out += _function_table(gtitle, package, present, own, source_of, example_of)
        leftover_funcs = sorted(n for n in func_entries if n not in used_funcs)
        if leftover_funcs:
            out += _function_table('Other functions', package, leftover_funcs, own, source_of, example_of)

    # 4. Re-exports grouped by owning package
    if reexports:
        by_owner: dict[str, list[str]] = {}
        for name, owner in sorted(reexports.items()):
            by_owner.setdefault(owner, []).append(name)
        out += [
            '## Re-exports { #api-reexports }', '',
            '| Package | Re-exported names |',
            '|---|---|',
        ]
        for owner, names in sorted(by_owner.items()):
            links = ', '.join(f'[`{n}`]({page_of(owner, n)})' for n in names)
            out.append(f'| `fp.{owner}` | {links} |')
        out.append('')

    return '\n'.join(out)
