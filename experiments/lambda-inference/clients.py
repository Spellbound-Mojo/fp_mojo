"""Isolated Mojo clients. Each row varies only the marked lambda signatures."""

from dataclasses import dataclass
from textwrap import indent


@dataclass(frozen=True)
class Callback:
    arguments: str
    result: str
    body: str
    effects: str = ""

    def render(self, form):
        args = self.arguments.split(", ")
        if form in ("bare", "conventions", "result"):
            args = [a.split(":")[0] for a in args]
        if form == "bare":
            args = [a.removeprefix("var ") for a in args]
        signature = ", ".join(args)
        if form != "bare" or self.effects:
            signature = f"({signature})"
        if self.effects:
            signature += " " + self.effects
        if form in ("full", "result"):
            signature += " -> " + self.result
        return f"lambda {signature}: {self.body}"


def clients():
    """Yield (identity, expected stdout, program) for each independent build."""
    double = Callback("x: Int", "Int", "x * 2")
    square = Callback("x: Int", "Int", "x * x")
    show = Callback("x: Int", "String", "String(x)")
    positive = Callback("x: Int", "Bool", "x > 0")
    add = Callback("a: Int, b: Int", "Int", "a + b")
    owned_add = Callback("var a: Int, var b: Int", "Int", "a + b")
    optional = Callback("x: Int", "Optional[Int]", "Optional(2 * x)")
    result = Callback("x: Int", "R", "R(Ok(x * 2))")

    def probe(name, setup, body, output, *callbacks, prelude=""):
        forms = ["full", "inputs", "result", "bare", "local"] if callbacks else ["control"]
        if any("var " in cb.arguments for cb in callbacks):
            forms.append("conventions")
        for form in forms:
            if form == "local":
                # Guarded clauses are compile-time parameters. An ordinary local
                # variable cannot supply a compile-time value to fp.when.
                binding = "comptime" if "fp.when[" in body else "var"
                names = [f"callback{i}" for i in range(len(callbacks))]
                definitions = [f"{binding} {key} = {cb.render('inputs')}"
                               for key, cb in zip(names, callbacks)]
                rendered = "\n".join([*definitions, body.format(*names)])
            else:
                rendered = body.format(*(cb.render(form) for cb in callbacks))
            source = setup.strip() + "\n\n\ndef main() raises:\n" + indent(prelude + rendered, "    ") + "\n"
            yield f"{name}-{form}", f"{output}\n", source

    native = "def apply(f: def(Int) thin -> Int) -> Int:\n    return f(21)"
    yield from probe("fixed", native, "print(apply({0}))", 42, double)
    generic = "def apply[T: Movable & Deinitable](f: def(Int) thin -> T) -> T:\n    return f(21)"
    yield from probe("generic", generic, "print(apply({0}))", 42, double)
    fixed_by_value = ("def apply[T: Movable & Deinitable](var x: T, f: def(var T) thin -> T) -> T:\n"
                      "    return f(x^)")
    yield from probe("same-type", fixed_by_value, "print(apply(21, {0}))", 42, double)
    closure = "def apply[F: def(Int) -> Int](f: F) -> Int:\n    return f(21)"
    yield from probe("closure", closure, "print(apply({0}))", 42, double)

    pipe = "from fp.functions import pipeline"
    items = "var xs: List[Int] = [3, -1, 4]\n"
    yield from probe("then", pipe, "print(pipeline(21).then({0}).get())", 42, double)
    yield from probe("then-string", pipe, "print(pipeline(21).then({0}).get())", 21, show)
    for prefix, imports, start, end in (
        ("eager", pipe, "pipeline(xs^)", ".get()"),
        ("lazy", "from fp.iteration import iterated", "iterated(xs^)", ".to_list()"),
    ):
        for op, cb, output in (("filter", positive, "[3, 4]"), ("map", square, "[9, 1, 16]")):
            yield from probe(f"{prefix}-{op}", imports,
                             items + f"print({start}.{op}({{0}}){end})", output, cb)

    lazy = "from fp.iteration import iterated"
    yield from probe("lazy-flat_map", lazy, items + "print(iterated(xs^).flat_map({0}).to_list())",
                     "[3, 3, -1, -1, 4, 4]", Callback("x: Int", "List[Int]", "List[Int]([x, x])"))
    yield from probe("fold", lazy, items + "print(iterated(xs^).fold_left({0}, 0))", 6, add)
    yield from probe("reduce", lazy, items + "print(iterated(xs^).reduce({0}))", 6, add)
    chain = items + "print(iterated(xs^).filter({0}).map({1}).fold_left({2}, 0))"
    yield from probe("chain", lazy, chain, 25, positive, square, add)
    yield from probe("capture", lazy, "print(iterated(xs^).filter({0}).to_list())",
                     "[3, 4]", Callback("x: Int", "Bool", "x > k", "{imm k}"),
                     prelude=items + "var k = 2\n")
    mixed = chain.format(positive.render("inputs"), square.render("full"), add.render("inputs"))
    yield from probe("mixed-chain", lazy, mixed, 25)
    owner = pipe + "\n\n\n@fieldwise_init\nstruct Owner(Movable):\n    var n: Int"
    yield from probe("move", owner, "print(pipeline(Owner(21)).then({0}).get().n)", 21,
                     Callback("var x: Owner", "Owner", "x^"))
    errors = pipe + """

@fieldwise_init
struct Bad(Movable):
    var n: Int


def check(n: Int) raises Bad -> Int:
    if n < 0:
        raise Bad(n)
    return n
"""
    yield from probe("raising", errors,
                     "try:\n    print(pipeline(-2).raising[Bad]().then({0}).get())\n"
                     "except error:\n    print(error.n)", -2,
                     Callback("x: Int", "Int", "check(x)", "raises Bad"))

    data = "from fp.data import Result, Ok, Err\n\ncomptime R = Result[Int, String]"
    for op, cb, inner in (("map", double, double), ("flat_map", result, optional)):
        yield from probe("result-" + op, data,
                         f"print(R(Ok(21)).{op}({{0}}).get_or(0))", 42, cb)
        yield from probe("optional-" + op, pipe,
                         f"print(pipeline(Optional(21)).{op}({{0}}).get_or(0))", 42, inner)
        yield from probe("selected-" + op, pipe + "\n" + data,
                         f"print(pipeline(R(Ok(21))).{op}({{0}}).get_or(0))", 42, cb)

    control = "from fp.control import fori_loop, while_loop, scan"
    yield from probe("fori", control, "print(fori_loop(0, 5, {0}, 0))", 10, owned_add)
    yield from probe("while-test", control + "\n\n\ndef step(var x: Int) -> Int:\n    return 2 * x",
                     "print(while_loop({0}, step, 1))", 16, Callback("x: Int", "Bool", "x < 10"))
    yield from probe("while-step", control + "\n\n\ndef test(x: Int) -> Bool:\n    return x < 10",
                     "print(while_loop(test, {0}, 1))", 16, Callback("var x: Int", "Int", "2 * x"))
    yield from probe("scan", control, items + "var pair = scan({0}, 0, xs^)\nprint(pair[0], pair[1])",
                     "6 [3, 2, 6]", Callback(owned_add.arguments, "Tuple[Int, Int]", "(a + b, a + b)"))

    io = "from fp.effects.async_runtime import IO, run\n\ncomptime Task = IO[Int, Int]"
    yield from probe("io-unit", io, "var outcome = run(IO[NoneType, Int].pure(None).map({0}))\n"
                     "print(outcome.take().get_or(0))", 42, Callback("u: NoneType", "Int", "42"))
    for op, cb in (("map", double), ("flat_map", Callback("x: Int", "Task", "Task.pure(2 * x)"))):
        yield from probe("io-" + op, io,
                         f"var outcome = run(Task.pure(21).{op}({{0}}))\nprint(outcome.take().get_or(0))", 42, cb)
    yield from probe("traverse", pipe + "\n" + data,
                     items + "print(pipeline(xs^).traverse({0}).get_or(List[Int]()))", "[6, -2, 8]", result)
    yield from probe("sequence", pipe, "var xs = List[Optional[Int]]([Optional(21)])\n"
                     "print(pipeline(xs^).sequence().get_or(List[Int]()))", "[21]")
    yield from probe("ap", pipe + "\nfrom fp.callables import as_unary",
                     "print(pipeline(Optional(as_unary({0}))).ap(Optional(21)).get_or(0))", 42, double)
    functions = "from fp.functions import flow, compose, partial, pipeline"
    for op, stages in (("flow", "inc, {0}"), ("compose", "{0}, inc")):
        yield from probe(op, functions + "\n\n\ndef inc(x: Int) -> Int:\n    return x + 1",
                         f"var f = {op}({stages})\nprint(pipeline(20).then(f).get())", 42, double)
    yield from probe("partial", functions,
                     "var f = partial({0}, 1)\nprint(pipeline(41).then(f).get())", 42, add)
    matching = "import fp\n" + data
    ok = Callback("x: Ok[Int]", "Int", "x.value")
    fallback = "lambda (e: Err[String]) -> Int: 0"
    yield from probe("match", matching, "print(fp.match(R(Ok(21)), {0}, " + fallback + "))", 21, ok)
    yield from probe("when", matching,
                     "print(fp.match(R(Ok(21)), fp.when[{0}, lambda (x: Ok[Int]) -> Int: 42], "
                     "lambda (x: R) -> Int: 0))", 42, Callback("x: Ok[Int]", "Bool", "x.value > 0"))
    expr = """import fp
from fp.adt import Data, Cases, Node, Value


@fieldwise_init
struct Num(Copyable, Equatable):
    var value: Int


@fieldwise_init
struct Plus[R: Value](Movable):
    var left: Self.R
    var right: Self.R


struct Expr(Data):
    comptime Layer[R: Value] = Cases[Num, Plus[R]]


comptime E = Node[Expr]"""
    yield from probe("rewrite", expr, "var x: E = Plus(E(Num(0)), E(Num(21)))\n"
                     "var y = fp.rewrite(x, fp.when[lambda (a: Plus[E]) -> Bool: a.left == Num(0), {0}])\n"
                     "print(y == Num(21))", "True", Callback("a: Plus[E]", "E", "a.right"))
