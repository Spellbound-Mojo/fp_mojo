"""Explicit MAX Graph columns for test_record_fields.mojo."""

import argparse

import numpy as np
from max.driver import Accelerator, Buffer, CPU
from max.dtype import DType
from max.engine import InferenceSession
from max.graph import DeviceRef, Graph, TensorType, ops


def check(device):
    shape = (3, 33)
    i = np.arange(np.prod(shape), dtype=np.int64).reshape(shape)
    columns = ((i - 50).astype(np.int32), (2**32 - 1 - 3 * i).astype(np.uint32))
    expected = 7 * (i - 50) + (2**32 - 1 - 3 * i)
    target = DeviceRef.from_device(device)
    fields = [TensorType(t, list(shape), device=target) for t in (DType.int32, DType.uint32)]
    with Graph("records", input_types=fields) as graph:
        left, right = (ops.cast(v.tensor, DType.int64) for v in graph.inputs)
        projected = left * ops.constant(7, dtype=DType.int64, device=target) + right
        graph.output(projected, ops.sum(projected, axis=1))
    session = InferenceSession(devices=[device])
    model = session.load(graph)
    inputs = [Buffer.from_numpy(a).to(device) for a in columns]
    results = model.execute(*inputs)
    device.synchronize()
    assert all(t.device == device for t in results)
    values, totals = [t.to(CPU()).to_numpy() for t in results]
    np.testing.assert_array_equal(values, expected, strict=True)
    np.testing.assert_array_equal(totals.reshape(-1), expected.sum(axis=1), strict=True)
    print("records", device, sum(a.nbytes for a in columns), values.nbytes + totals.nbytes)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cpu", action="store_true", help="check the built-in host graph")
    check(CPU() if parser.parse_args().cpu else Accelerator())
