# error: cannot implicitly convert
from fp.control import scan, ScanError, ScanLengthError
from fluent_fold_support import Step,Once,Bare
def wrong[o:ImmOrigin](ref[o] owner:List[Int]) raises ScanLengthError -> Tuple[Span[Int,o],List[Int]]:
    var local:List[Int]=[1]
    var view=Span(local).as_imm()
    return scan(Step[Tuple[type_of(view),Int],Never,type_of(view)]((view,0)),view,List[Int]())
def main() raises:
    var owner:List[Int]=[0]
    _=wrong(owner)
