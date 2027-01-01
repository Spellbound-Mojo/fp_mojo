# error: invalid call to 'product_n': violated constraint
from fp.functions import pipeline
from fp.data import Result,Ok,Err
from fp.algebra import StringMonoid
def main(): _ = pipeline(Result[Int,List[String]](Ok(1))).accumulate_errors().product_n((Result[Int,String](Ok(2)),)).get()
