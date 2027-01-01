"""A move-only running state with independent text outputs."""
from fp.iteration import iterated, map_accumulate
from fp.functions import partial


@fieldwise_init
struct RunningTotal(Movable):
    var value: Int


def priced(scale: Int, total: Int, quantity: Int) -> Tuple[Int, Int]:
    var next_total = total + scale * quantity
    return (next_total, next_total)


def main():
    var calls=0
    @always_inline
    def step(var carry: RunningTotal,var item: Int) {mut calls}->Tuple[RunningTotal,String]:
        calls+=1
        carry.value+=item
        var text="total="+String(carry.value)
        return (carry^,text^)
    var values=iterated(range(1,5)).scan_map(RunningTotal(0),step)
    print("before consuming:",calls)
    print(values^.take(3).to_list())
    print("steps:",calls)
    print("empty:",iterated(range(0)).scan_map(RunningTotal(0),step).to_list())
    print("steps after empty:",calls)
    var price = partial(priced, 3)
    print("prices:", iterated(range(1,4)).scan_map(0, price).to_list())
    print("reused:", iterated(range(1,3)).scan_map(10, price).to_list())
    var accumulated = map_accumulate(range(1, 4), 0, price)
    print("final total:", accumulated[0])
    print("collected:", accumulated[1])
    print("moved:", iterated(range(1,3)).scan_map(0, price^).to_list())
