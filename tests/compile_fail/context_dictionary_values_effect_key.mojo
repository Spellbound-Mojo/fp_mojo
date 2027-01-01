# error: no matching method in call to 'find_effect'
from fp.algebra import OptionalFamily
from fp.functions import pipeline
from context_find_contract_support import Even


def main():
    _ = pipeline(Dict[Int, String]()).values().find_effect(Even[OptionalFamily]()).get()
