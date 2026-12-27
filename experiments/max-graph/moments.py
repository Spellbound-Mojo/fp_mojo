"""Built-in MAX counterpart for test_device_fusion.mojo's two moments."""

import argparse
import time

import numpy as np
from max.driver import Accelerator, Buffer, CPU
from max.dtype import DType
from max.engine import InferenceSession
from max.graph import DeviceRef, Graph, TensorType, ops


def compare(n, rounds):
    assert 0 < n <= 1 << 20 and 0 < rounds <= 100
    raw = np.arange(n, dtype=np.int32) * 37 % 64
    expected = raw.astype(np.int64) + 1
    reference = [expected.sum(), (expected * expected).sum()]
    device = Accelerator()
    target = DeviceRef.from_device(device)
    tensor = TensorType(DType.int32, [n], device=target)
    with Graph("moments", input_types=[tensor]) as graph:
        x = graph.inputs[0].tensor + ops.constant(1, dtype=DType.int32, device=target)
        wide = ops.cast(x, DType.int64)
        graph.output(ops.sum(wide), ops.sum(wide * wide))
    session = InferenceSession(devices=[device])
    begin = time.perf_counter_ns()
    model = session.load(graph)
    print("load_ns", time.perf_counter_ns() - begin)
    host = Buffer.from_numpy(raw)
    for i in range(rounds + 1):
        begin = time.perf_counter_ns()
        data = host.to(device)
        device.synchronize()
        ready = time.perf_counter_ns()
        results = model.execute(data)
        submitted = time.perf_counter_ns()
        device.synchronize()
        done = time.perf_counter_ns()
        values = [r.to(CPU()).to_numpy().item() for r in results]
        end = time.perf_counter_ns()
        assert all(r.device == device for r in results)
        assert values == reference
        print("sample", i, ready - begin, submitted - ready, done - ready, end - done, end - begin)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("size", type=int)
    parser.add_argument("rounds", type=int)
    args = parser.parse_args()
    compare(args.size, args.rounds)
