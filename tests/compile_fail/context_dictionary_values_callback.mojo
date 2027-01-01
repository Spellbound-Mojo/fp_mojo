# error: no matching method in call to 'map'
from fp.functions import pipeline, Identity

def main():
    var values = Dict[String, Int]()
    _ = pipeline(values^).values().map(Identity[String]())
