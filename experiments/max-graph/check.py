"""Run a registered FP Mojo kernel between two MAX ops on one accelerator."""

import argparse
from pathlib import Path

import numpy as np
from max.driver import Accelerator, Buffer, CPU
from max.dtype import DType
from max.engine import InferenceSession
from max.graph import DeviceRef, Graph, TensorType, ops


def projection(values, device, dtype, numerator, output_type):
    incremented = values + ops.constant(1, dtype=dtype, device=device)
    return ops.custom(
        name="fp_guarded",
        device=device,
        values=[incremented],
        out_types=[output_type],
        parameters={"numerator": numerator},
    )[0].tensor


def load(extension, dtype, output_dtype, numerator, diagnostic):
    device = Accelerator()
    target = DeviceRef.from_device(device)
    tensor = TensorType(dtype, ["length"], device=target)
    output = TensorType(output_dtype, ["length"], device=target)
    with Graph(
        "fp_projection",
        input_types=[tensor],
        custom_extensions=[
            extension.with_name("fp.mojoc"), extension.with_name("_fp_gpu.mojoc"), extension
        ],
    ) as graph:
        projected = projection(graph.inputs[0].tensor, target, dtype, numerator, output)
        total = ops.sum(projected)
        if diagnostic:
            graph.output(projected, total)
        else:
            graph.output(total)
    session = InferenceSession(devices=[device])
    return device, session.load(graph)


def reject_mismatched_output(extension):
    try:
        load(extension, DType.int32, DType.int16, 12, True)
    except RuntimeError as err:
        if "fp_guarded requires equal input and output dtypes" not in str(err.__cause__):
            raise
    else:
        raise AssertionError("MAX accepted an inconsistent output dtype")
    print("mismatched output rejected", flush=True)


def run(extension, dtype, host_type, numerator, diagnostic):
    device, model = load(extension, dtype, dtype, numerator, diagnostic)
    for length in [5, 1, 31, 32, 33, 127, 128, 129, 5]:
        raw = np.resize(np.array([-1, 1, 3, -1, 2], dtype=host_type), length)
        expected = np.array(
            [numerator // (int(x) + 1) if x >= 0 else 0 for x in raw], dtype=host_type
        )
        origin = Buffer.from_numpy(raw).to(device)
        results = model.execute(origin)
        assert all(x.device == device for x in results)
        if diagnostic:
            actual = results[0].to(CPU()).to_numpy()
            np.testing.assert_array_equal(actual, expected, strict=True)
        summed = results[-1].to(CPU()).to_numpy()
        assert summed.size == 1 and summed.item() == int(expected.sum())
    print(host_type.__name__, numerator, diagnostic, "passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("extension", type=Path)
    extension = parser.parse_args().extension.resolve(strict=True)
    reject_mismatched_output(extension)
    for dtype, host in [(DType.int32, np.int32), (DType.int16, np.int16)]:
        for numerator in [12, 24]:
            for diagnostic in [True, False]:
                run(extension, dtype, host, numerator, diagnostic)


if __name__ == "__main__":
    main()
