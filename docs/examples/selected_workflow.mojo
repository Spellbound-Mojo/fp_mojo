"""Parse, total and combine with one native error selection."""
from fp.functions import pipeline
from fp.data import Result, Ok, Err, ok
from std.testing import assert_equal

@fieldwise_init
struct WorkflowTransportFailure(Movable):
    var status: Int

def parse(var text: String) raises WorkflowTransportFailure -> Result[Int, String]:
    if text == "offline": raise WorkflowTransportFailure(503)
    var amount: Int
    try: amount = atol(text)
    except: return Err(String("invalid amount"))
    guard amount >= 0 else:
        return Err(String("negative amount"))
    return Ok(amount)

def receipt(var amount: Int, var shipping: Int, var tax: Int) -> String:
    return "total: " + String(amount + shipping + tax)

def checkout(var amounts: List[String]) raises WorkflowTransportFailure -> Result[String, String]:
    return (pipeline(amounts^)
        .raising[WorkflowTransportFailure]()
        .sum_by_effect(parse)
        .map_n((ok[String](5), ok[String](2)), receipt)
        .get())

def checkout_text(var amounts: List[String]) raises Int -> String:
    """Display validation errors to the customer and propagate transport status codes."""
    try:
        return checkout(amounts^).raise_on_err()
    except String as message:
        return message^
    except WorkflowTransportFailure as failure:
        raise failure.status


def main() raises:
    var accepted_text: String
    var rejected_text: String
    try:
        accepted_text = checkout_text(List[String](["12", "15"]))
        rejected_text = checkout_text(List[String](["12", "invalid", "15"]))
    except _:
        raise Error("unexpected transport failure")
    assert_equal(accepted_text, "total: 34")
    print(accepted_text)
    assert_equal(rejected_text, "invalid amount")
    print(rejected_text)

    var status = 0
    try:
        _ = checkout_text(List[String](["offline"]))
    except code:
        status = code
    assert_equal(status, 503)
    print("transport:", status)
