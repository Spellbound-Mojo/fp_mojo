# error: no matching method in call to 'any_effect'
from fp.functions import partial, pipeline_values


def above(limit: Int, value: Int) -> Optional[Bool]:
    return Optional(value > limit)


def main():
    var predicate = partial(above, 5)
    _ = pipeline_values(Dict[Int, String]()).any_effect(predicate).get()
