"""One Graph with both registered operations and no intermediate host copy."""

from pathlib import Path
import sys

import numpy as np
from max.driver import Accelerator, Buffer, CPU
from max.dtype import DType
from max.engine import InferenceSession
from max.graph import DeviceRef, Graph, TensorType

from lowering import extensions, guarded, scan
from scan import reference


def check(extension):
    device = Accelerator()
    target = DeviceRef.from_device(device)
    source = TensorType(DType.int32, [66], device=target)
    seed = TensorType(DType.int32, [2], device=target)
    with Graph("fp_composed", input_types=[source, seed, seed],
               custom_extensions=extensions(extension)) as graph:
        xs, a, b = [v.tensor for v in graph.inputs]
        states, items = scan(guarded(xs, 72), a, b, reverse=True)
        graph.output(states, items)
    model = InferenceSession(devices=[device]).load(graph)
    for shift in (0, 2, -3):
        xs = np.arange(66, dtype=np.int32) % 7 + shift
        a = np.array([2, 7], dtype=np.int32)
        b = np.array([1, 4], dtype=np.int32)
        guarded_values = np.zeros_like(xs)
        np.floor_divide(72, xs, out=guarded_values, where=xs > 0)
        expected = reference(guarded_values, a, b, 33, True)
        owners = [Buffer.from_numpy(x).to(device) for x in (xs, a, b)]
        actual = model.execute(*owners)
        device.synchronize()
        for result, want in zip(actual, expected, strict=True):
            assert result.device == device
            np.testing.assert_array_equal(result.to(CPU()).to_numpy(), want, strict=True)
    print("composed projection and scan passed")


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve(strict=True))
