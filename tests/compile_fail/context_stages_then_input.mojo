# error: @4 no matching method in call to 'then'
from fp.functions import pipeline
def wrong(var value: String) -> Int: return value.byte_length()
def main(): _ = pipeline(1).then(wrong).get()
