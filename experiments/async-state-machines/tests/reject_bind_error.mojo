# error: @6 function instantiation failed
# error: comptime assert Self.Next.Error == Self.Error and _ErrorCompatible[Self.Error, Self.F.Error]
from state_machine import pure, bind, run
from composition import Add

def main():
    _ = run(bind(pure[String](7), Add()))
