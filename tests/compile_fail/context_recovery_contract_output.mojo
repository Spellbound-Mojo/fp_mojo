# error: @14 invalid call to 'recovered': violated constraint
from fp.algebra import ApplicativeError
from fp.algebra.contracts import RecoverContract
from fp.callables import UnaryContract
from fp.functions import pipeline

def recovered[I: ApplicativeError, V: Movable & Deinitable, H: UnaryContract & Movable & Deinitable](var source: V, var handler: H) raises RecoverContract[I,V,H].Error -> RecoverContract[I,V,H].Out where RecoverContract[I,V,H].Compatible:
    return pipeline[I](source^).recover(handler^).get()

from fp.functions import Identity
from fp.algebra import ResultFamily
from fp.data import Result, Err
def main():
    _ = recovered[ResultFamily[String]](Result[Int,String](Err(String("x"))), Identity[String]())
