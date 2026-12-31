# error: Fold.contramap: expected a repeatable projection to the child input
from fp.iteration import sum


def render(x: Int) -> String:
    return String(x)


def main():
    _ = sum().contramap(render)
