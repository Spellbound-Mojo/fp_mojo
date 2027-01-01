from fp.functions import pipeline
# error: constraint
from fp.algebra import StringMonoid
from fp.data import Result, Ok

def main():
    _ = pipeline(Result[Int,List[String]](Ok(1))).accumulate_errors[StringMonoid]().product_n(
        (Result[Int,List[String]](Ok(2)),)).get()
