# error: no matching method in call to 'par_map_n'
from fp import pipeline, Result, Ok

def same(var x: Int) -> Int:
    return x

def main():
    var x = Result[Int, List[String]](Ok(1))
    _ = pipeline(x^).par_map_n(Tuple(), same)
