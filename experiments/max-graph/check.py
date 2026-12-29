"""Compare standard Graph operations and the optional Mojo callback."""

import argparse
from pathlib import Path

import numpy as np
from max.driver import Accelerator, Buffer, CPU
from max.dtype import DType
from max.engine import InferenceSession
from max.graph import DeviceRef, Graph, TensorType, ops
from lowering import extensions, guarded, guarded_callback


def projection(values, device, dtype, numerator, output_type, callback):
    incremented = values + ops.constant(1, dtype=dtype, device=device)
    if callback:
        return guarded_callback(incremented, numerator, _output=output_type)
    return guarded(incremented, numerator)


def load(extension, dtype, output_dtype, numerator, diagnostic, *, cpu=False):
    device = CPU() if cpu else Accelerator()
    target = DeviceRef.from_device(device)
    tensor = TensorType(dtype, ["length"], device=target)
    output = None if dtype == output_dtype else TensorType(output_dtype, ["length"], device=target)
    with Graph(
        "fp_projection",
        input_types=[tensor],
        custom_extensions=extensions(extension) if extension else [],
    ) as graph:
        projected = projection(graph.inputs[0].tensor, target, dtype, numerator, output, extension is not None)
        total = ops.sum(projected)
        if diagnostic:
            graph.output(projected, total)
        else:
            graph.output(total)
    session = InferenceSession(devices=[device])
    return device, session.load(graph)


def inspect_standard(dtype):
    # Build the accelerator graph even when execution is on a CPU worker.
    target = DeviceRef.GPU()
    source = TensorType(dtype, ["length"], device=target)
    with Graph("guarded_standard", input_types=[source]) as graph:
        values = projection(graph.inputs[0].tensor, target, dtype, 12, None, False)
        total = ops.sum(values)
        assert values.device == total.device == target
        assert values.dtype == dtype
        graph.output(values, total)
    # Check the pre-optimization Graph only. MAX owns later kernel choices.
    ir = str(graph)
    assert "fp_guarded" not in ir and "transfer" not in ir
    assert ir.index("rmo.select") < ir.index("rmo.div")


def reject_mismatched_output(extension):
    try:
        load(extension, DType.int32, DType.int16, 12, True)
    except RuntimeError as err:
        if "fp_guarded requires equal input and output dtypes" not in str(err.__cause__):
            raise
    else:
        raise AssertionError("MAX accepted an inconsistent output dtype")
    print("mismatched output rejected", flush=True)


def run(extension, dtype, host_type, numerator, diagnostic, *, cpu=False):
    device, model = load(extension, dtype, dtype, numerator, diagnostic, cpu=cpu)
    limits = np.iinfo(host_type)
    samples = np.array([-1, 1, 3, limits.min, 2, limits.max - 1], dtype=host_type)
    for length in [5, 1, 31, 32, 33, 127, 128, 129, 5]:
        raw = np.resize(samples, length)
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
    route = "callback" if extension else "standard"
    print(route, host_type.__name__, numerator, diagnostic, "passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("extension", type=Path, nargs="?")
    parser.add_argument("--cpu", action="store_true", help="check standard ops on CPU")
    args = parser.parse_args()
    extension = args.extension.resolve(strict=True) if args.extension else None
    if extension:
        if args.cpu:
            parser.error("the callback requires a GPU")
        reject_mismatched_output(extension)
    for dtype, host in [(DType.int32, np.int32), (DType.int16, np.int16)]:
        inspect_standard(dtype)
        for numerator in [12, 24]:
            for diagnostic in [True, False]:
                run(None, dtype, host, numerator, diagnostic, cpu=args.cpu)
                if extension:
                    run(extension, dtype, host, numerator, diagnostic)


if __name__ == "__main__":
    main()
