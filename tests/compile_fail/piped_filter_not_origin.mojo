# error: no matching method in call to 'filter_not'
from fp.functions import pipeline

def mismatch(left: List[Int], right: List[Int]):
    var views: List[type_of(Span(left))] = [Span(left)]
    def select(view: type_of(Span(right))) {right} -> Bool:
        return len(view) > 0
    _ = pipeline(views^).filter_not(select).get()

def main():
    mismatch([1], [2])
