# error: lacking evidence to prove correctness
from fp.data import Result,Ok,Err
from shared_sequencing_support import Maker,Projection
def wrong(left:List[Int],right:List[Int]) -> Result[Int,type_of(Span(left))]:
    comptime L=type_of(Span(left))
    comptime R=type_of(Span(right))
    var factory=Projection(Result[Int,R](Err(Span(right))))
    _=Result[Int,L](Ok(1)).flat_pair_with(factory^)
    return Ok(1)
def main():
    var left:List[Int]=[1]
    var right:List[Int]=[2]
    _=wrong(left,right)
