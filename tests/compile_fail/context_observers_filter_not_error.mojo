# error: @4 no matching method
from fp.functions import pipeline
def callback(value: String) raises String -> Bool: raise String("wrong")
def main(): _ = pipeline(List[String](["value"])).raising[Int]().filter_not(callback).get()
