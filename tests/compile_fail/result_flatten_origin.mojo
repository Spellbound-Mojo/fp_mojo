# error: invalid call to 'flatten'
from fp.data import Result,Ok,Err
def main():
    var left:List[Int]=[1]
    var right:List[Int]=[2]
    comptime Left=type_of(Span(left))
    comptime Right=type_of(Span(right))
    var inner=Result[Int,Right](Err(Span(right)))
    var outer=Result[Result[Int,Right],Left](Ok(inner^))
    _=outer^.flatten()
