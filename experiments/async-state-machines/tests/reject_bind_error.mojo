# error: @7 function instantiation failed
# error: comptime assert Self.Next.Error == Self.Error and _ErrorCompatible[Self.Error, Self.F.Error]
from fp.effects._async.composition import pure, bind
from fp.effects._async.kernel import run
from composition import Add

def main():
    _ = run(bind(pure[String](7), Add()))
