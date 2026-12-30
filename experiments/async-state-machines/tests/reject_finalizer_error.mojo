# error: finalizer requires the same exact error type
from fp.effects._async.finalization import guarantee
from fp.effects._async.composition import pure
def main():
    _ = guarantee(pure[Int](1), pure[String](2))
