# error: use of uninitialized value 'stream'
from fp.iteration import iterated

def main():
    var stream = iterated(range(3))
    _ = stream^.to_list()
    _ = stream^.to_list()
