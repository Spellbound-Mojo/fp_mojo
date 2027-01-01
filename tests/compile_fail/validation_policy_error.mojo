from fp.functions import pipeline
# error: constraint
from fp.data import Result,Ok
from fp.algebra import StringMonoid

def add(a:Int,b:Int)->Int:return a+b
def main():
    _=pipeline(Result[Int,List[String]](Ok(1))).accumulate_errors[StringMonoid]().map_n((Result[Int,List[String]](Ok(2)),),add).get()
