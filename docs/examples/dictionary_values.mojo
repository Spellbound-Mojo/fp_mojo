"""Select values once; each transformation keeps the native dictionary."""
from fp import pipeline

def text(var value: Int) -> String: return String(value)
def length(var value: String) -> Int: return value.byte_length()
def main() raises:
    var scores = Dict[String, Int]()
    scores["Ada"] = 42
    scores["Mo"] = 7
    var lengths = pipeline(scores^).values().map(text).map(length).get()
    print("lengths:", lengths["Ada"], lengths["Mo"])
