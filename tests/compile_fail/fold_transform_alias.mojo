# error: aliasing values passed mutably
from fp.iteration import sum


def main():
    var seen = 0
    def project(x: Int) {ref seen} -> Int:
        seen += 1
        return x

    def accept(x: Int) {ref seen} -> Bool:
        seen += 1
        return x > 0

    _ = sum().contramap(project).filter(accept)
