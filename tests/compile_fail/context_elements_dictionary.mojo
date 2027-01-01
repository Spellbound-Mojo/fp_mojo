# error: invalid call to 'elements'
from fp.functions import pipeline
def main():
    # Dictionary value selection remains the explicit .values() operation.
    _ = pipeline(Dict[String, Int]()).elements()
