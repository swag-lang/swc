# Pixel image compute benchmark

This probe times straight RGBA8 inversion, gamma, contrast and cropping at three input resolutions. The timed interval ends when
the host image is ready to read. It includes table generation, pipeline creation, copies and waits incurred by
the operation. Filling the input and computing the one-pixel CPU reference happen outside
the timed interval. Pixel's GPU overload currently receives an open device for these measurements.
The probe reports device startup separately, reads the device's peak allocation, and verifies color and alpha at both corners after every invocation. Use the Pixel tests for full-image parity.

Build the checkout-local compiler with `python tools/tool.py swc`. From the repository root, use
that compiler for each command in a fresh process.

```text
swc run -f bench/image-compute-benchmark/filters.swgs -e native -bc release
swc run -f bench/image-compute-benchmark/filters.swgs -e native -bc release --run-arg auto
swc run -f bench/image-compute-benchmark/filters.swgs -e native -bc release --run-arg gpu
```

The first command forces CPU execution. The second reports the actual choice made by Auto. They run
inversion by default. Append `--run-arg gamma`, `--run-arg contrast` or `--run-arg crop` to choose another operation.
The crop measures a centered half-width and half-height region and checks its resulting dimensions.
The third requires a compatible integrated or discrete device. Record the revision, compiler,
adapter and driver for each measurement. Each row reports a first call and the nearest-rank
median and p95 of 20 subsequent calls. Values shorter than the microsecond resolution can read
as zero. Use the separate Vulkan integration tests for validation-layer checks.


On a host with a compatible integrated or discrete Vulkan adapter and the validation layer,
run full-image parity, including all 256 input byte values for gamma and contrast.

```text
python tools/tool.py std test pixel -bc release --test-tag integration.image.compute.hardware
```
