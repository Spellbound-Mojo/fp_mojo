from fp.functions import pipeline
# error: no matching method in call to 'map_n'
from fp.data import Result,Ok

def bad(left:List[Int],right:List[Int]):
    comptime L=type_of(Span(left))
    comptime R=type_of(Span(right))
    def keep(var value:R,b:Int)->R:return value
    _=pipeline(Result[L,List[String]](Ok(Span(left)))).accumulate_errors().map_n((Result[Int,List[String]](Ok(1)),),keep).get()
def main():bad([1],[2])
