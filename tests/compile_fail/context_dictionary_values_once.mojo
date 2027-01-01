# error: no matching method in call to 'map'
from fp.functions import pipeline
from fp.callables import OnceUnary

@fieldwise_init
struct Once(OnceUnary):
    comptime Arg = Int
    comptime Out = String
    def call_once(deinit self, var value: Int) -> String: return String(value)

def main():
    var values = Dict[String, Int]()
    _ = pipeline(values^).values().map(Once())
