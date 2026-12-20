# error: @6 no matching method
from fp.functions import pipeline
def callback(mut value: String) raises Int -> Bool:
    return True
def main():
    _ = pipeline(List[String](["value"])).raising[Int]().filter_not(callback).get()
