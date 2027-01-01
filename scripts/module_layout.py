"""Public packages and declaration providers; paths are relative to src/fp."""
import re

PUBLIC_PACKAGES = ('callables', 'functions', 'adt', 'data', 'iteration', 'arrays', 'control', 'algebra', 'algebra.contracts', 'effects', 'matching', 'effects.async_runtime', 'effects.async_runtime.protocols')


def split_public_name(name, packages=PUBLIC_PACKAGES):
    """Separate a reviewed namespace from its declaration or type method."""
    matches = [p for p in packages if name.startswith(p + '.')]
    if not matches:
        raise ValueError('Unknown public namespace: ' + name)
    package = max(matches, key=len)
    return package, name[len(package) + 1:]

# Public operations declared as compile-time callable values rather than `def`.
# The algebra entries are ordinary functions since the core simplification.
CALLABLE_ENTRIES = frozenset()

# Keep declarations at their physical owner; package initializers only re-export.
SOURCE_MODULES = (
    *(( 'callables', 'callables/' + name) for name in ('protocols', 'invoke', 'native', '_receiver')),
    ('functions', 'functions/pipeline'),
    ('functions', 'functions/context'),
    ('functions', 'functions/_recovery'),
    ('functions', 'functions/_outcomes'),
    ('functions', 'functions/composition'),
    ('functions', 'callables/_identity'),
    ('functions', 'functions/kleisli'),
    ('functions', 'functions/flipped'),
    ('functions', 'functions/tupled'),
    ('functions', 'functions/untupled'),
    ('functions', 'callables/products'),
    ('functions', 'functions/products'),
    ('functions', 'functions/partial'),
    ('iteration', 'iteration/folds'),
    ('iteration', 'iteration/consumers'),
    ('iteration', 'iteration/grouping'),
    ('iteration', 'iteration/non_empty'),
    ('iteration', 'iteration/adapters'),
    ('iteration', 'iteration/chaining'),
    ('iteration', 'iteration/derived'),
    ('iteration', 'iteration/reductions'),
    ('iteration', 'iteration/effectful'),
    ('iteration', 'iteration/prefixes'),
    ('iteration', 'iteration/indexed'),
    ('iteration', 'iteration/terminals'),
    ('iteration', 'iteration/branching'),
    ('iteration', 'iteration/alignment'),
    ('iteration', 'iteration/scans'),
    ('iteration', 'iteration/runs'),
    ('arrays', 'arrays/_expression'),
    ('arrays', 'arrays/_execution'),
    ('arrays', 'arrays/_plan'),
    ('arrays', 'arrays/_jobs'),
    ('arrays', 'arrays/_stages'),
    ('arrays', 'arrays/_math'),
    ('arrays', 'algebra/_parallel'),
    ('arrays', 'arrays/_terminals'),
    ('arrays', 'iteration/_lanes'),
    ('arrays', 'arrays/terminals'),
    ('arrays', 'arrays/indexed'),
    ('control', 'control/loops'),
    ('control', 'control/scan'),
    *(( 'algebra', 'algebra/' + name) for name in ('protocols', 'operations', 'filtering', 'conditional', 'errors', 'error_mapping', 'instances', 'collections', '_primitive_contracts', '_contracts', 'sequencing', '_outcomes', '_derived', '_traversal', 'monoids', 'validation', 'accumulate', 'non_empty', 'ior', 'absence', 'looping', 'parallel')),
    *(( 'effects', 'effects/' + name) for name in ('protocols', 'async_protocols', 'reader', 'state', 'writer', 'layers', 'operations', 'capabilities', 'async_capabilities', 'projections', 'outcomes', 'resources', '_io_core', '_native_resource_io', 'scoped', 'finalization', 'effectful_resources', 'fibers', 'coordination', '_interruption')),
    ('data', 'data/_result'),
    ('data', 'data/_attempt'),
    ('data', 'data/_capture'),
    ('data', 'data/result'),
    ('data', 'data/non_empty_list'),
    ('data', 'data/control'),
    ('data', 'data/ior'),
    ('adt', 'adt/protocols'),
    ('adt', 'adt/reclaim'),
    ('adt', 'adt/data'),
    ('adt', 'adt/indirect'),
    ('adt', 'adt/algorithms'),
    ('adt', 'adt/unique'),
    ('adt', 'adt/graph'),
    ('matching', 'matching/clauses'),
    ('matching', 'matching/matcher'),
)

ASYNC_PROVIDERS = (
    ('effects.async_runtime', 'effects/_async/engine', ('IO', 'Async', 'AsyncPar', 'Fiber', 'Background', 'RaceWinner', 'RacePairResult', 'Ref', 'Deferred')),
    ('effects.async_runtime', 'effects/_async/fibers', ('FiberInfo', 'FiberStatus')),
    ('effects.async_runtime', 'effects/_async/supervisor', ('Supervisor',)),
    ('effects.async_runtime', 'effects/_async/engine', ('Resource',)),
    ('effects.async_runtime', 'effects/_async/coordination', ('Queue', 'Semaphore')),
    ('effects.async_runtime', 'effects/_async/host', ('Clock', 'Driver', 'TestControl', 'run')),
    ('effects.async_runtime', 'effects/_async/runtime', ('Runtime', 'ExecutionContext')),
    ('effects.async_runtime', 'effects/_async/executor', ('ScheduleTrace',)),
    ('effects.async_runtime', 'effects/_async/profile', ('Profile',)),
    ('effects.async_runtime', 'effects/_async/kernel', ('Progress', 'IORuntimeConfig')),
    ('effects.async_runtime', '_internal/time', ('Duration', 'Instant', 'SystemTime')),
    ('effects.async_runtime', 'effects/_async/racing', ('RaceResult',)),
    ('effects.async_runtime', 'effects/_async/finalization', ('Poll',)),
    ('effects.async_runtime', 'effects/_async/callbacks', ('Completion',)),
    ('effects.async_runtime', 'effects/_async/scheduling/blocking_pool', ('BlockingPool',)),
    ('effects.async_runtime', 'effects/_interruption', ('Interruption',)),
    ('effects.async_runtime.protocols', 'effects/_async/kernel', ('Machine',)),
    ('effects.async_runtime.protocols', 'effects/_async/scopes', ('ScopedMachine', 'CleanupMachine')),
    ('effects.async_runtime.protocols', 'effects/_async/kernel', ('Step', 'Wait')),
    ('effects.async_runtime.protocols', '_internal/waking', ('Signal',)),
    ('effects.async_runtime.protocols', 'effects/async_runtime/protocols', ('Context',)),
    ('effects.async_runtime.protocols', 'effects/_async/descriptors', ('await_readable', 'await_writable')),
    ('effects.async_runtime', '_internal/os', ('OSError',)),
)

def _contract(name):
    return name.endswith('Contract')


def _not_contract(name):
    return not name.endswith('Contract')


def admits(names, name):
    """Whether a provider's name filter (None, a collection or a predicate) admits a name."""
    return names is None or (names(name) if callable(names) else name in names)


def declaration_providers():
    yield from ASYNC_PROVIDERS
    for package, provider in SOURCE_MODULES:
        # Operation contracts are published under fp.algebra.contracts,
        # at their physical owners; the algebra package keeps everything else.
        if package == 'algebra':
            yield 'algebra', provider, _not_contract
            yield 'algebra.contracts', provider, _contract
        else:
            yield package, provider, None
    yield 'functions', 'callables/native', ('as_unary', 'as_binary')
    # The payload thread-safety marker and assertion share one private owner with the walk.
    yield 'effects', '_internal/thread_safety', ('ThreadTransferable', 'assert_thread_transferable')


def public_providers(root):
    result = {}
    for package, provider, names in declaration_providers():
        for name in re.findall(r'^(?:def|struct|trait|comptime) `?([A-Za-z]\w*)',
                               (root / f'src/fp/{provider}.mojo').read_text(), re.M):
            if not admits(names, name):
                continue
            key = package + '.' + name
            if key in result and result[key] != provider:
                raise ValueError('Ambiguous public declaration: ' + key)
            result[key] = provider
    return result


def reexported_names(root, packages):
    """Each public name a package's __init__.mojo imports, as package.name."""
    result = set()
    for package in packages:
        init = root / 'src/fp' / package.replace('.', '/') / '__init__.mojo'
        if not init.is_file():
            continue
        for body in re.findall(r'^from [\w.]+ import (\([^)]*\)|.+)$', init.read_text(), re.M):
            for item in body.strip('()').split(','):
                name = item.split(' as ')[-1].strip().strip('`')
                if name and not name.startswith('_'):
                    result.add(package + '.' + name)
    return result


def module_name(path, root, *, qualified=False):
    """Keep core-relative names by default; qualify cross-package graphs."""
    parts = path.relative_to(root / ('src' if qualified else 'src/fp')).with_suffix('').parts
    if parts[-1] == '__init__' and len(parts) > 1:
        parts = parts[:-1]
    return '.'.join(parts)


def declared_imports(path):
    """Include external imports when checking the boundary between packages."""
    # A docstring can show a client importing the package that defines it.
    # Keep indented imports in real function bodies in the dependency graph.
    source = re.sub(r'^[ \t]*("""|\'{3}).*?\1', '', path.read_text(), flags=re.M | re.S)
    return (set(re.findall(r'^\s*from ([\w.]+) import', source, re.M)) |
            set(re.findall(r'^\s*import ([\w.]+)', source, re.M)))


def module_imports(path, root, *, qualified=False):
    """Resolve imports once, optionally retaining other package dependencies."""
    result = set()
    parent = path.parent.relative_to(root / 'src').parts
    for name in declared_imports(path):
        if name.startswith('.'):
            level = len(name) - len(name.lstrip('.'))
            prefix = parent[:len(parent) - level + 1]
            name = '.'.join((*prefix, *name[level:].split('.'))).rstrip('.')
        if qualified:
            result.add(name)
        elif name.startswith('fp.'):
            result.add(name[3:])
    return sorted(result)
