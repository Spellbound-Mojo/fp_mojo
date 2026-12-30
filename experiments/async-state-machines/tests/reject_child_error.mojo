# error: value passed to 'other' cannot be converted from 'IO[Int, String]' to 'IO[Int, Int]'
from fp.effects.async_runtime import IO
from fp.effects._async.kernel import run

def main():
    _ = run(IO[Int, Int].pure(7).both(IO[Int, String].pure(9)))
