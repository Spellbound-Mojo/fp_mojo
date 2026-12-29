"""Exercise placement independently of MAX imports and hardware availability."""

from std.testing import assert_true
from fp.iteration._placement import _Placement, _Cost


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
