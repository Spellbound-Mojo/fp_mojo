# error: no matching method in call to 'flat_map'
from fp.functions import pipeline, Identity

def main():
    var values = Dict[String, Int]()
    _ = pipeline(values^).values().flat_map(Identity[Int]())
