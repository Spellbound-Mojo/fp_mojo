# error: 'Deferred' parameter 'T' has 'Copyable & Deinitable' type
from fp.effects.async_runtime import Deferred
from coordination_owned import Owner

def main():
    var deferred = Deferred[Owner]()
    _ = deferred^
