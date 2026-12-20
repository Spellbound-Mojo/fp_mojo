# error: @9 no matching method
from fp.functions import pipeline
from fp.algebra import OptionalFamily
def main():
    var calls = 0
    def callback(var value: String) raises Int {mut calls} -> Optional[Bool]:
        calls += 1
        return Optional(True)
    _ = pipeline(List[String](["value"])).raising[Int]().traverse_tap[OptionalFamily](callback).get()
