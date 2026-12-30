# error: type 'Driver' does not conform to 'Deinitable'
from fp.effects._async.kernel import Driver
from fp.effects._async.composition import pure

def main():
    var driver = Driver(pure[Int](42))
    _ = driver.poll(0)
