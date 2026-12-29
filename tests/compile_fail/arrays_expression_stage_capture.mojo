# error: no matching function in call to 'stage'
from fp.arrays import stage


def main():
    var values: List[Int16] = [1]

    def host(var x: Int16) {ref values} -> Int16:
        return x + values[0]

    _ = stage[host]()
