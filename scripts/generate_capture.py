"""Generate finite native capture signatures; execution stays in canonical callables.

Mojo argument conventions are part of a function type. Each argument bundle
therefore has one storage layout and invocation boundary per native shape.
The generator enumerates those shapes; it never generates Result handling.
"""

from itertools import product
from pathlib import Path
import re
import sys

from fp_tools.codegen import run_generator_cli

from generate_nary_syntax import MAX as MAX_OWNED
from native_signatures import (
    MD,
    Operand,
    variants,
    argument,
    factory_pointer,
    function_signature,
    pointer_signature,
    native_dispatch,
    native_invocation,
)

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "src/fp/data/_capture.mojo"
ARGUMENT_OUTPUT = ROOT / "src/fp/callables/_arguments.mojo"
MODES = {
    "r": ("borrow", "ImmOrigin"),
    "m": ("mutable", "MutOrigin"),
    "o": ("take", None),
}
MAX_MIXED = 3
SHAPES = [shape for n in range(MAX_MIXED + 1) for shape in product(MODES, repeat=n)]
SHAPES += [("o",) * n for n in range(MAX_MIXED + 1, MAX_OWNED + 1)]
ARGUMENT_TYPES = ("A", "B", *(f"A{i}" for i in range(2, MAX_OWNED)))
ARGUMENT_NAMES = ("first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth")


def allows_keywords(shape):
    # Mixed conventions and keyword packs share one finite native boundary.
    # Larger owned calls reuse the native tuple adapter without a new ABI.
    return len(shape) <= MAX_MIXED


LAYOUTS = [
    (shape, kw)
    for shape in SHAPES
    for kw in (False, True)
    if not kw or allows_keywords(shape)
]


def tag(shape, kw=False):
    return "".join(shape).upper() + ("K" if kw else "") or "Z"


def parameters(shape, kw=False):
    """Payloads followed by their borrowed origins and optional keyword type."""
    items = {c: MD for c in ARGUMENT_TYPES[:len(shape)]}
    for c, mode in zip(ARGUMENT_TYPES, shape):
        origin = MODES[mode][1]
        if origin:
            items[c.lower()] = origin
    if kw:
        items["K"] = MD
    return items


def declaration(params):
    return ", ".join(f"{name}: {bound}" for name, bound in params.items())


def storage_type(shape, kw, params):
    return "_Arguments" + tag(shape, kw) + (f"[{params}]" if params else "")


def construct(shape, kw, values, *, previous=()):
    """Move each owner once into the final layout, preserving pointer origins."""
    args = ["Self." + name if name in previous else name for name in parameters(shape, kw)]
    target = "_Args" + tag(shape, kw) + "[" + ", ".join([*args, "Self.E"]) + "]"
    return target, f"{target}(Tuple({', '.join(values)}))"


def storage(shape, kw):
    name = storage_type(shape, kw, declaration(parameters(shape, kw)))
    types = []
    for c, mode in zip(ARGUMENT_TYPES, shape):
        types.append(f"Pointer[Self.{c}, Self.{c.lower()}]" if MODES[mode][1] else "Self." + c)
    if kw:
        types.append("StringDict[Self.K]")
    return (f"struct {name}(_NativeArguments, not Deinitable):\n"
            f"    comptime Values = Tuple[{', '.join(types)}]\n")


def unpack(shape, kw):
    slots = [c.lower() + "_value" for c in ARGUMENT_TYPES[:len(shape)]]
    if kw:
        slots.append("options")
    pattern = ", ".join(slots) + ("," if len(slots) == 1 else "")
    return slots, f"        var ({pattern}) = arguments^\n" if slots else ""


def native(shape, kw):
    header = f"    @staticmethod\n    def _invoke[R: {MD}, E: {MD}, F: {MD}, raising: Bool](var arguments: Self.Values, function: F) raises E -> R:\n"
    types = ["Self." + t for t in ARGUMENT_TYPES[:len(shape)]]
    if len(shape) > 2 and all(m == "o" for m in shape) and not kw:
        # The existing n-ary boundary owns tuple extraction and native calls.
        # Capture only binds its arguments and adds the canonical catch boundary.
        adapter = f"_NativeNary{len(shape)}[" + ", ".join(
            types + ["R", "E", "F", "raising", "origin_of(function)"]
        ) + "]"
        return header + f"        return {adapter}(Pointer(to=function)).call(arguments^)\n\n"
    slots, pattern = unpack(shape, kw)
    header += pattern
    values = [slot + ("[]" if MODES[m][1] else "") for slot, m in zip(slots, shape)]
    delegated = native_invocation(
        shape, types, values,
        keyword="Self.K" if kw else None, keyword_value="options",
    )
    if delegated is not None:
        return header + "        return " + delegated + "\n\n"
    # As in tuple application, run knows each consumed type at admission.
    # Keep its _NativeOwnedArg projection. Inferred stateful calls already
    # use the mutable/owned view selected above.
    return (
        header
        + native_dispatch(
            shape,
            types,
            values,
            keyword="Self.K" if kw else None,
            keyword_value="options", indent="        ", known_owned=True,
        )
        + "\n"
    )


def transitions(shape, kw, *, context):
    if kw:
        return ""
    static = "    @staticmethod\n" if context else ""
    receiver = "" if context else "deinit self, "
    previous = parameters(shape)
    slots, pattern = unpack(shape, False)
    if slots:
        # Mojo can destructure an owned tuple, but not a nested field.
        pattern = "        var arguments = self._arguments^\n" + pattern
    values = [slot + ("^" if m == "o" else "") for slot, m in zip(slots, shape)]
    out = []
    if allows_keywords(shape):
        target, expr = construct(shape, True, [*values, "values^"], previous=previous)
        out.append(
            f"{static}    def kwargs[K: {MD}, //]({receiver}{'' if context else '/, '}var **values: K) -> {target}:\n"
            f"{pattern}        return {expr}\n\n"
        )
    for mode, (name, origin) in MODES.items():
        extended = shape + (mode,)
        if extended not in SHAPES:
            continue
        c = ARGUMENT_TYPES[len(shape)]
        fresh = {k: v for k, v in parameters(extended).items() if k not in previous}
        convention = f"ref[{c.lower()}]" if origin else "var"
        value = "Pointer(to=value)" if origin else "value^"
        target, expr = construct(extended, False, [*values, value], previous=previous)
        out.append(
            f"{static}    def {name}[{declaration(fresh)}, //]({receiver}{convention} value: {c}) -> {target}:\n"
            f"{pattern}        return {expr}\n\n"
        )
    return "".join(out)


def builder(shape, kw):
    params = parameters(shape, kw)
    out = [
        f'@fieldwise_init\nstruct _Args{tag(shape,kw)}[{declaration(dict(params, E=MD))}](Movable):\n'
    ]
    stored = storage_type(shape, kw, ", ".join("Self." + name for name in params))
    out += [f"    comptime _Layout = {stored}\n    var _arguments: Self._Layout.Values\n"]
    return "".join(out) + methods(shape, kw, context=False)


def methods(shape, kw, *, context):
    # The root fixes the error before callback inference. Builders also
    # transfer their argument tuple. Both use precisely the same overloads.
    receiver = "self" if context else "deinit self"
    layout = "_ArgumentsZ" if context else "Self._Layout"
    values = "Tuple()" if context else "self._arguments^"
    out = []

    def admit(parameters, callback, result, error, raising, conditions=()):
        bracket = "[" + ", ".join(parameters) + "]" if parameters else ""
        where = " where " + " and ".join(conditions) if conditions else ""
        out.append(
            f"    def run{bracket}({receiver}, {callback}) -> Result[{result}, {error}]{where}:\n"
            f"        return _attempt_bound[{result}, {error}, {raising}, {layout}]({values}, function)\n\n"
        )

    inputs = ", ".join(argument("Self." + t, mode) for t, mode in zip(ARGUMENT_TYPES, shape))
    keyword = "Self.K" if kw else None
    for error, raising, void in (
        ("Never", False, False),
        ("Self.E", True, False),
        ("Never", False, True),
        ("Self.E", True, True),
        ("Never", True, False),
        ("Never", True, True),
    ):
        result = "type_of(None)" if void else "R"
        typ = function_signature(
            inputs, error=error if raising else None, result=None if void else "R", keyword=keyword,
        )
        gen = [] if void else [f"R: {MD}"]
        gen += ["q: ImmOrigin", "//", f"F: {typ}"]
        conditions = ("Self.E != Never",) if raising and error == "Never" else ()
        admit(gen, "ref[q] function: F", result, error, raising, conditions)

    # The literal Never specialization resolves the native read/read tie with
    # the selected-error closure signature. It retains the same ABI evidence
    # as inferred-error thin calls, including generic selected error contexts.
    operands = [
        Operand("Self." + c, m, read_parameter="P" if i == 0 else "Q" if i == 1 else f"P{i}")
        for i, (c, m) in enumerate(zip(ARGUMENT_TYPES, shape))
    ]
    for native_kind in ("pure", "raising", "never"):
        raising = native_kind != "pure"
        for void in (False, True):
            for abi in variants(operands, None if void else "R"):
                gen = [name + ": " + bound for name, bound in abi.parameters]
                if native_kind == "raising":
                    gen += ["X: " + MD]
                err = "X" if native_kind == "raising" else "Never"
                result = "type_of(None)" if void else "R"
                typ = pointer_signature(
                    operands, abi, error=err if raising else None, result=None if void else "R",
                    keyword=keyword,
                )
                conditions = list(abi.conditions) + (
                    ["_DefaultErrorAdmits[Self.E, X]"] if native_kind == "raising" else []
                )
                admit(gen + ["//"] if gen else [], f"function: {typ}", result, err, raising, conditions)
    out.append(transitions(shape, kw, context=context))
    return "".join(out)


header = '''"""Argument-first native capture admission, generated by scripts/generate_capture.py.

Select native errors and bind argument conventions before admitting a callback.
Borrowed slots retain their origins; consumed slots and keyword packs are owned.
Each transition builds a native tuple using the layout from
callables._arguments. The receiver consumes the tuple,
so native cleanup handles a partially transferred value if the callback raises.
No allocation or type erasure is added.
"""
from fp.callables.protocols import ThunkContract, MutableUnary
from fp.callables.native import _NativeOwnedArg
from fp.data._result import Result
from fp.data._attempt import _attempt_bound, _attempt_once
from fp._internal.errors import _DefaultErrorAdmits

'''
argument_imports = [
    "_Arguments" + tag(shape, kw)
    for shape, kw in LAYOUTS
]
out = [
    header,
    "from fp.callables._arguments import " + ", ".join(argument_imports) + "\n\n",
]
argument_output = [
    '"""Native argument layouts and invocation, generated by generate_capture.py.\n\nNo error-selection metadata or Result dependency belongs to these bundles.\nEach invocation consumes its bundle and borrows the callback.\n"""\nfrom std.builtin.rebind import rebind, rebind_var, downcast\nfrom std.collections import StringDict\nfrom .native import (_NativeOwnedArg, _call_native_binary, _call_native, _call_native_borrow, _call_native_thunk, _call_native_keywords, _NativeMutatingRef, _NativeMutOwnedRef, _NativeMutatingKeywordsRef, _NativeMutOwnedKeywordsRef)\n\n'
]
argument_output += ["from ._binding import _NativeArguments\n"]
argument_output += ["from ._nary import " + ", ".join(f"_NativeNary{n}" for n in range(3, MAX_OWNED + 1)) + "\n\n"]
for shape, kw in LAYOUTS:
    argument_output += [storage(shape, kw), native(shape, kw)]
    out += [builder(shape, kw)]


def arguments_source():
    return (
        "\n".join(line.rstrip() for line in "".join(argument_output).splitlines()).rstrip()
        + "\n"
    )


# Constructing the zero-size context fixes E before native overload selection.
out += ['''@fieldwise_init
struct Capture[E: Movable & Deinitable = Error](ImplicitlyCopyable):
    """Select native errors, bind arguments, and capture one call as a Result.

    `Capture[E].mutable(state).take(value^).run(callback)` fixes the error type,
    argument types and ownership before callback inference. Use `borrow` for
    shared access, `mutable` for exclusive access, and `take` for consumption.
    Up to three mixed positional operands can be followed by `kwargs`. `args` binds
    zero to eight consumed operands, or extend an owned bundle with `take`. The bundle is movable and runs once.
    An unused bundle destroys its owned arguments without calling anything.

    Construct `Capture[E]()` before direct `run` or `stateful` admission.
    This fixes E before a native callback is matched. A reusable context such
    as `var capture = Capture[E]()` also provides `capture.args(...)`,
    `capture.borrow(...)`, `capture.mutable(...)`, `capture.take(...)` and
    `capture.kwargs(...)`; it stores no arguments and is reusable after errors.

    Pure functions produce `Result[R, Never]`; raising closures retain E.
    Raising plain functions keep their own error under the default Error
    context; any other selected E must match it.
    No-value callbacks return `Result[None, E]`. Native callbacks are borrowed
    for the call; library thunk owners are consumed and retain their own error.
    Thunks use consuming, mutable, then shared receiver priority. Pass
    `mut_ref(thunk)` to retain a reusable owner and its updated state.
    Empty keyword packs require K or a typed dictionary. `stateful` owns an
    explicit state value for repeated calls through a plain native function.
    Its owner is a mutable unary callable returning Result without raising.
    Pass mut_ref(owner) to map or traverse while retaining its state, or move
    owner into the operation. Mapping keeps outcomes; traversal stops on Err.

    Examples:
        ```mojo
        var text = String("Mojo")
        var size = Capture.take(text^).run(length)
        comptime assert type_of(size) == Result[Int, Never]
        assert_equal(raise_on_err(size^), 4)
        ```

    See also:
        `docs/examples/attempt_selectors.mojo`

    Parameters:
        E: The native closure error type, selected before inference; Error by default.
    """
''', methods((), False, context=True)]
out += ["""    def run[F: ThunkContract & Movable & Deinitable](self, var function: F) -> Result[F.Out, F.Error]:
        return _attempt_once(function^)
"""]
# Stateful storage uses the same mutable/owned argument bundle. Its native
# factory is thin: users pass owned mutable state explicitly, not in captures.
state_class = """struct _Stateful[S: Movable & Deinitable, A: Movable & Deinitable,
                R: Movable & Deinitable, E: Movable & Deinitable,
                F: Movable & Deinitable, raising: Bool](MutableUnary):
    var _state: Self.S
    var _function: _OptionalCell[Self.F]
    comptime Arg = Self.A
    comptime Out = Result[Self.R, Self.E]
    comptime Error = Never
    def __init__(out self, var function: Self.F, var state: Self.S):
        self._function = Optional(function^)
        self._state = state^
    def state(ref self) -> ref[self._state] Self.S:
        return self._state
    def into_state(deinit self) -> Self.S:
        return self._state^
    def run(mut self, var value: Self.A) -> Result[Self.R, Self.E]:
        comptime Layout = _ArgumentsMO[Self.S, Self.A, origin_of(self._state)]
        return _attempt_bound[Self.R, Self.E, Self.raising, Layout]((Pointer(to=self._state), value^), self._function.value())
    def call_mut(mut self, var value: Self.Arg) -> Self.Out:
        return self.run(value^)

"""
state_factory = ""
for raising in (False, True):
    for void in (False, True):
        operands = [Operand("S", "m"), Operand("A", "o", known=False)]
        for abi in variants(operands, None if void else "R"):
            gen = ["S: " + MD] + [name + ": " + bound for name, bound in abi.parameters]
            if raising:
                gen += ["X: " + MD]
            err = "X" if raising else "Never"
            result = "type_of(None)" if void else "R"
            typ = pointer_signature(operands, abi, error=err if raising else None, result=None if void else "R")
            pointer = factory_pointer(abi)
            conditions = list(pointer.conditions) + (
                ["_DefaultErrorAdmits[Self.E, X]"] if raising else []
            )
            condition = " where " + " and ".join(conditions) if conditions else ""
            gen += [name + ": " + bound for name, bound in pointer.parameters]
            target = f"_Stateful[S, A, {result}, {err}, type_of(function), {raising}]"
            state_factory += f'    def stateful[{", ".join(gen+['//'])}](self, {pointer.argument}: {typ}, var state: S) -> {target}{condition}:\n        return {target}(function, state^)\n'
out += [state_factory]
for n in range(MAX_OWNED + 1):
    shape = ("o",) * n
    types = ARGUMENT_TYPES[:n]
    names_ = ARGUMENT_NAMES[:n]
    gen = "[" + ", ".join([f"{t}: {MD}" for t in types] + ["//"]) + "]" if n else ""
    args = ", ".join(f"var {name}: {t}" for name, t in zip(names_, types))
    result, expr = construct(shape, False, [name + "^" for name in names_])
    out += [f"    @staticmethod\n    def args{gen}({args}) -> {result}:\n        return {expr}\n\n"]
out += [state_class]
out.insert(1, "from fp.callables.products import _OptionalCell\n\n")


def source():
    return "\n".join(line.rstrip() for line in document("".join(out)).splitlines()) + "\n"


def document(text):
    """Document every root overload; the private bundle contract is in the guide."""
    pos = text.index("struct Capture[")
    before, public = text[:pos], text[pos:]
    descriptions = {
        "run": (
            "Call once and retain the exact outcome.",
            "The callback output in Ok, or its declared error in Err.",
        ),
        "borrow": (
            "Bind a shared positional argument before selecting a callback.",
            "A consumed-once bundle borrowing the original value and origin.",
        ),
        "mutable": (
            "Bind an exclusive positional argument before selecting a callback.",
            "A consumed-once bundle retaining exclusive access to the original value.",
        ),
        "take": (
            "Move a positional argument into a pending call.",
            "A consumed-once bundle owning the argument.",
        ),
        "kwargs": (
            "Move a homogeneous native keyword pack into a pending call.",
            "A consumed-once bundle owning the keyword dictionary.",
        ),
        "args": (
            "Bind consumed positional arguments for a single call.",
            "A consumed-once argument bundle; owned positional calls support up to eight operands. Mixed conventions and keyword packs support at most three positional operands.",
        ),
        "stateful": (
            "Own explicit state for repeated calls through a plain native function.",
            "A movable mutable unary callable returning Result, with run(value), state() and into_state() methods.",
        ),
    }
    parameter_docs = {
        "A": "The first argument type, including its origins.",
        "B": "The second argument type, including its origins.",
        "S": "The owned state type, including its origins.",
        "R": "The callback result type, inferred from the callback.",
        "X": "The inferred native callback error type.",
        "P": "The native register read type, equal to the bound argument.",
        "Q": "The second native register read type, equal to the bound argument.",
        "K": "The keyword value type, inferred from nonempty values or supplied explicitly.",
        "F": "The exact callback type, preserving its native signature and captures.",
        "a": "The first argument origin, inferred from the bound value.",
        "q": "The callback origin, inferred from the borrowed function.",
    }
    parameter_docs.update({t: f"The {name} argument type, including its origins." for t, name in zip(ARGUMENT_TYPES, ARGUMENT_NAMES)})
    argument_docs = {
        "function": "The callback to invoke; native callbacks are borrowed, library thunk owners consumed.",
        "state": "The explicit state, moved into the reusable owner.",
        "value": "The value to bind using this method’s ownership convention.",
        "first": "The first value, consumed.",
        "second": "The second value, consumed.",
        "values": "The homogeneous keyword values, consumed.",
    }

    argument_docs.update({name: f"The {name} value, consumed." for name in ARGUMENT_NAMES})

    def add(match):
        signature, name = match.group(0), match.group(1)
        summary, returns = descriptions[name]
        params = (
            signature.split("](", 1)[0].split("[", 1)[1]
            if "[" in signature.split("(", 1)[0]
            else ""
        )
        parameters = re.findall(r"(?:^|, )([A-Za-z][A-Za-z0-9]*):", params)
        # Parse argument names from the signature separately from native type parameters.
        names = [n for n in argument_docs if re.search(r"\b" + n + r":", signature)]
        docs = ['        """' + summary + "\n"]
        if parameters:
            docs += ["\n        Parameters:\n"] + [
                "            " + p + ": " + parameter_docs[p] + "\n" for p in parameters
            ]
        if names:
            docs += ["\n        Args:\n"] + [
                "            " + n + ": " + argument_docs[n] + "\n" for n in names
            ]
        docs += ["\n        Returns:\n            " + returns + '\n        """\n']
        return signature + "".join(docs)

    root, tail = public.split("struct _Stateful[", 1)
    root = re.sub(r"    def (\w+)[^\n]+:\n", add, root)
    return before + root + "struct _Stateful[" + tail


def targets():
    return (
        (OUTPUT, source()),
        (ARGUMENT_OUTPUT, arguments_source()),
    )


if __name__ == "__main__":
    sys.exit(run_generator_cli(__doc__, targets, script_name="scripts/generate_capture.py"))
