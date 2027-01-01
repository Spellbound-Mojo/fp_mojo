# error: invalid call to 'par_product_n'
from fp import pipeline, Result, Ok

def main():
    var x = Result[Int, List[String]](Ok(1))
    _ = pipeline(x^).par_product_n(Tuple())
