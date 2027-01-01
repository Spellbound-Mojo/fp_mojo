from fp.functions import pipeline
# error: invalid call to 'accumulate_errors': lacking evidence
from fp.data import Result, Ok

def main():
    _ = pipeline(Result[Int,String](Ok(1))).accumulate_errors().product_n((Result[Int,String](Ok(2)),)).get()
