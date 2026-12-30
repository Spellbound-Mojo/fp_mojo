# error: no matching function in call to 'indexed'
# error: expected '(index >= Int(0))'
from fp.arrays import indexed


def main():
    _ = indexed[-1]()
