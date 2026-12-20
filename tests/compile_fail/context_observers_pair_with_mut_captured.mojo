# error: @8 no matching method
from fp.functions import pipeline
def main():
    var calls = 0
    def callback(mut value: String) raises Int {mut calls} -> Int:
        calls += 1
        return 1
    _ = pipeline(List[String](["value"])).raising[Int]().pair_with(callback).get()
