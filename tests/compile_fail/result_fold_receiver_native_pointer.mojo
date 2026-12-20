# error: @8 invalid call to 'invoke_borrowed_once': value passed to 'handler' cannot be converted from 'def(x: Int) thin -> Int' to 'H'
from fp.callables import invoke_borrowed_once
from fp.data import Result, Ok, Err
from result_fold_receiver_support import Handler, Bare
def value(x: Int) -> Int: return x
def main():
    var callback = value
    _ = invoke_borrowed_once[Never](1,callback)
