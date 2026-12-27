"""Compose the native recurrence with MAX operations and compare all outputs."""

import argparse
from pathlib import Path
from time import perf_counter_ns

import numpy as np
from max.driver import Accelerator, Buffer, CPU
from max.dtype import DType
from max.engine import InferenceSession
from max.graph import DeviceRef, Graph, TensorType, ops


def reference(source, first, second, width, reverse):
    values = source.reshape(len(first), width)
    result = np.empty_like(values)
    final = np.empty(2 * len(first), dtype=source.dtype)
    for batch, row in enumerate(values):
        a, b = int(first[batch]), int(second[batch])
        for i in range(width - 1, -1, -1) if reverse else range(width):
            a = (a % 251 + (int(row[i]) + 1) % 251) % 251
            b = (b % 251 * 17 + a) % 251
            result[batch, i] = b
        final[2 * batch:2 * batch + 2] = a, b
    return final, result.reshape(-1)


def load(extension, dtype, width, batches, reverse, *, wrong_dtype=False, wrong_rank=False, wrong_size=False, built_in=False):
    device = Accelerator()
    target = DeviceRef.from_device(device)
    scalar = TensorType(dtype, [batches], device=target)
    source = TensorType(dtype, [batches * width], device=target)
    final = TensorType(DType.int32 if wrong_dtype else dtype,
                       [batches, 2] if wrong_rank else [batches * 2 - int(wrong_size)], device=target)
    with Graph("fp_batched_scan", input_types=[source, scalar, scalar],
               custom_extensions=[extension.with_name("fp.mojoc"),
                                  extension.with_name("_fp_gpu.mojoc"), extension]) as graph:
        xs, a, b = [x.tensor for x in graph.inputs]
        xs = xs + ops.constant(1, dtype=dtype, device=target)
        if built_in:
            rows = ops.reshape(xs, [batches, width])
            parts = [None] * width
            for i in range(width - 1, -1, -1) if reverse else range(width):
                a = (a % 251 + rows[:, i] % 251) % 251
                b = ((b % 251) * 17 + a) % 251
                parts[i] = b
            ends = ops.reshape(ops.stack([a, b], axis=1), [2 * batches])
            emitted = ops.reshape(ops.stack(parts, axis=1), [batches * width]) if width else xs
        else:
            results = ops.custom("fp_scan", device=target, values=[xs, a, b],
                                 out_types=[final, source],
                                 parameters={"width": width, "batches": batches, "reverse": reverse})
            ends, emitted = [result.tensor for result in results]
        # Both returned buffers participate in subsequent graph execution.
        graph.output(ends + ops.constant(1, dtype=dtype, device=target),
                     emitted + ops.constant(2, dtype=dtype, device=target))
    return device, InferenceSession(devices=[device]).load(graph)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("extension", type=Path)
    extension = parser.parse_args().extension.resolve(strict=True)
    for kwargs, diagnostic in [({"wrong_dtype": True}, "fp_scan requires equal dtypes"),
                               ({"wrong_rank": True}, "fp_scan requires rank-one tensors")]:
        try:
            load(extension, DType.int16, 3, 2, False, **kwargs)
        except RuntimeError as err:
            if diagnostic not in str(err.__cause__):
                raise
        else:
            raise AssertionError("invalid Graph output accepted")
        print(diagnostic, "rejected", flush=True)
    device, invalid = load(extension, DType.int32, 3, 2, False, wrong_size=True)
    try:
        invalid.execute(*[Buffer.from_numpy(np.zeros(n, dtype=np.int32)).to(device) for n in (6, 2, 2)])
        device.synchronize()
    except RuntimeError as err:
        if "fp_scan requires exact declared extents" not in str(err) + str(err.__cause__):
            raise
    else:
        raise AssertionError("invalid output extent accepted")
    print("invalid output extent rejected", flush=True)
    for dtype, native in [(DType.int16, np.int16), (DType.int32, np.int32)]:
        for reverse in (False, True):
            for width, batches in [(0, 3), (1, 3), (33, 129)]:
                device, model = load(extension, dtype, width, batches, reverse)
                xs = (np.arange(width * batches) % 37).astype(native)
                a = (np.arange(batches) + 5).astype(native)
                b = np.full(batches, 2, dtype=native)
                expected = reference(xs, a, b, width, reverse)
                inputs = [Buffer.from_numpy(x).to(device) for x in (xs, a, b)]
                elapsed = []
                for trial in range(4):
                    start = perf_counter_ns()
                    results = model.execute(*inputs)
                    device.synchronize()
                    elapsed.append(perf_counter_ns() - start)
                    assert all(x.device == device for x in results)
                    host = [x.to(CPU()).to_numpy() for x in results]
                    np.testing.assert_array_equal(host[0], expected[0] + 1, strict=True)
                    np.testing.assert_array_equal(host[1], expected[1] + 2, strict=True)
                print(native.__name__, reverse, width, batches, "completed ns", elapsed, flush=True)
                if dtype == DType.int32 and not reverse:
                    baseline_device, baseline = load(extension, dtype, width, batches, reverse, built_in=True)
                    baseline_inputs = [Buffer.from_numpy(x).to(baseline_device) for x in (xs, a, b)]
                    elapsed = []
                    for trial in range(4):
                        start = perf_counter_ns()
                        results = baseline.execute(*baseline_inputs)
                        baseline_device.synchronize()
                        elapsed.append(perf_counter_ns() - start)
                        host = [x.to(CPU()).to_numpy() for x in results]
                        np.testing.assert_array_equal(host[0], expected[0] + 1, strict=True)
                        np.testing.assert_array_equal(host[1], expected[1] + 2, strict=True)
                    print("built-in", width, batches, "completed ns", elapsed, flush=True)


if __name__ == "__main__":
    main()
