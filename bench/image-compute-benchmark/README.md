# Pixel image compute benchmark

This probe times straight RGBA8 inversion at three resolutions. The timed interval ends when
the host image is ready to read. It includes all pipeline creation, copies and waits incurred by
the operation. Pixel's GPU overload currently receives an open device for these measurements.
The probe reports device startup separately, reads the device's peak allocation, and verifies
one color byte and alpha after every invocation. Use the Pixel tests for full-image parity.

Build the checkout-local compiler with `python tools/tool.py swc`. From the repository root, use
that compiler for each command in a fresh process.

```text
swc run -f bench/image-compute-benchmark/invert.swgs -e native -bc release
swc run -f bench/image-compute-benchmark/invert.swgs -e native -bc release --run-arg auto
swc run -f bench/image-compute-benchmark/invert.swgs -e native -bc release --run-arg gpu
```

The first command forces CPU execution. The second reports the actual choice made by Auto.
The third requires a compatible integrated or discrete device. Record the revision, compiler,
adapter and driver for each measurement. Each row reports a first call and the nearest-rank
median and p95 of 20 subsequent calls. Values shorter than the microsecond resolution can read
as zero. Use the separate Vulkan integration tests for validation-layer checks.
