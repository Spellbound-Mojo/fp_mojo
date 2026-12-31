# error: Fold.map: incompatible errors
from fp.iteration import count


def accept(x: Int) raises Int -> Bool:
    return x > 0


def render(var x: Int) raises StopIteration -> String:
    return String(x)


def main():
    _ = count().filter(accept).map(render)
