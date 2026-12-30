"""Exercise placement independently of MAX imports and hardware availability."""

from std.testing import assert_true
from fp.arrays import Exclusion
from fp.iteration._placement import _Placement, _Cost, _Estimates, _Backend


def main() raises:
    for packed in [False, True]:
        var local = _Placement(
            device_input=False, device_output=False, queued=False, host=True,
            packs=packed, accelerator=True,
        )
        assert_true(local.scalar and local.simd == packed and not local.device)
        assert_true(local.choose(False) == .scalar)
        assert_true((local.choose(True) == .simd) == packed)
        var queued = _Placement(
            device_input=True, device_output=True, queued=True, host=True,
            packs=True, accelerator=packed, allow_transfer=True,
        )
        assert_true(not queued.scalar and not queued.simd)
        assert_true((queued.choose() == .unavailable) == (not packed))
        assert_true((queued.choose() == .device) == packed)
    for packed in [True, False]:
        var candidates = _Placement(
            device_input=False, device_output=False, queued=False, host=True, packs=packed,
            accelerator=True, allow_transfer=True, allow_wait=True,
        )
        var prices = _Estimates(False)
        prices.price(10, 3, 1, _Cost(0, 0, 20, 0, 0))
        # The faster SIMD quote must not discount a scalar-only CPU.
        assert_true(candidates.decide(prices).backend == (_Backend.simd if packed else _Backend.device))
        prices.price(10, 1, 1, _Cost(0, 0, 10, 0, 0))
        assert_true(candidates.decide(prices).backend == .scalar)
        assert_true(candidates.decide(prices, force=Optional(_Backend.device)).reason == .override)
    var host = _Cost(0, 0, 19, 0, 0)
    var device = _Cost(10, 2, 2, 2, 10)
    for resident in [False, True]:
        var both = _Placement(
            device_input=resident, device_output=resident, queued=False,
            host=True, packs=True, accelerator=True, allow_transfer=True, allow_wait=True,
        )
        assert_true((both.choose(True) == .device) == resident)
        assert_true((both.choose(True, cpu_cost=Optional(host.copy())) == .device) == resident)
        assert_true(both.choose(
            True, cpu_cost=Optional(host.copy()), device_cost=Optional(device.copy())
        ) == .simd)
        assert_true(both.choose(
            True, uses=2, cpu_cost=Optional(host.copy()), device_cost=Optional(device.copy())
        ) == .device)
    var no_copy = _Placement(
        device_input=False, device_output=True, queued=True,
        host=True, packs=True, accelerator=True,
    )
    assert_true(no_copy.choose(
        True, uses=99, cpu_cost=Optional(host^), device_cost=Optional(device^)
    ) == .unavailable)
    var no_wait = _Placement(
        device_input=True, device_output=True, queued=False,
        host=False, packs=False, accelerator=True,
    )
    assert_true(no_wait.choose() == .unavailable)
    assert_true(no_wait.device_exclusion == .wait)
    assert_true(no_copy.device_exclusion == .transfer)
    for i in range(5):
        var denied = _Placement(
            device_input=False, device_output=False, queued=False, host=True, packs=True,
            empty=i == 0, accelerator=i > 1, encodable=i > 2, storage=i > 3, indexable=False,
        )
        var reasons = [Exclusion.empty, Exclusion.context, Exclusion.layout, Exclusion.storage, Exclusion.index_range]
        assert_true(denied.device_exclusion == reasons[i])
        assert_true(denied.decide(_Estimates(True), force=Optional(_Backend.device)).backend == .unavailable)
