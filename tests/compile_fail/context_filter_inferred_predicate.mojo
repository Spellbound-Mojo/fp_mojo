# error: @6 cannot implicitly convert 'Int' value to 'Bool'
from fp.functions import pipeline


def main():
    _ = pipeline(List[Int]([1])).filter(lambda x: x + 1)
