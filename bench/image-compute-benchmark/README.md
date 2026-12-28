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

## Physical inversion baseline

Revision `a8d55dc0ec6ebab1833a2c4374c3ede63c17e607` on Windows 11 build 26300, native Release.
Intel Iris Xe driver 32.0.101.5768 and NVIDIA RTX 4050 Laptop driver 32.0.15.5599.
Each cell gives first call, warm median and warm p95 in microseconds. The warm series is 20 calls.

| Input | CPU | Intel Iris Xe | NVIDIA RTX 4050 Laptop |
| --- | ---: | ---: | ---: |
| 1 × 1 | 0 / 0 / 0 | 32,982 / 1,764 / 2,197 | 15,178 / 3,714 / 6,756 |
| 1,920 × 1,080 | 135 / 80 / 109 | 32,237 / 8,310 / 9,789 | 7,532 / 9,170 / 10,283 |
| 3,840 × 2,160 | 717 / 581 / 707 | 28,119 / 19,644 / 22,535 | 18,190 / 21,984 / 24,215 |

Device startup took 243,098 µs on Intel and 831,046 µs on NVIDIA. Both allocated a peak of
335,544,320 driver bytes. Keep native placement for standalone host inversion at these sizes.

## Resident batch

`batch.swgs` runs a centered crop, nearest resize back to the original dimensions, gamma,
and a full histogram. The timed interval includes the final image and histogram readback.
It reports per-run upload and readback bytes, passes, barriers, waits and pipeline activity.
The device startup and the peak allocated driver memory are reported separately. Use the same
machine, adapter and process conditions for the native and hardware probes. Each iteration
compares the whole image and all histogram bins outside the timed interval.

```text
swc run -f bench/image-compute-benchmark/batch.swgs -e native -bc release
swc run -f bench/image-compute-benchmark/batch.swgs -e native -bc release --run-arg gpu
```

Append `--run-arg quick` to omit the 4K row. Append `--run-arg auto` for the default Auto
policy, which uses CPU when the caller provides no profile. Select a physical adapter with
`SWAG_VULKAN_ADAPTER` when running the GPU probe.

### Adjacent color operations

Append `--run-arg color-pair` to apply gamma and contrast before the histogram. The resident
plan composes their exact byte tables into one dispatch. Append `--run-arg eager` to run the
same operators through their synchronous Image overloads. Both plans compare every output sample
and histogram bin against the native reference on each iteration. Run them in separate processes
with an identical device selection to compare time to the same usable output. The resident trace
reports transfers and waits. Both modes also report the driver pipeline binds in the final run.

```text
swc run -f bench/image-compute-benchmark/batch.swgs -e native -bc release --run-arg gpu --run-arg color-pair
swc run -f bench/image-compute-benchmark/batch.swgs -e native -bc release --run-arg gpu --run-arg color-pair --run-arg eager
```

### Physical resident baseline

Revision `44ecfef3f3743cb584e9356f99b88ada4adc6bdc` on Windows 11 build 26300, native Release.
The adapters and driver versions match the inversion baseline above. Each cell gives first call,
warm median and warm p95 in microseconds.

| Input | CPU | Intel Iris Xe | NVIDIA RTX 4050 Laptop |
| --- | ---: | ---: | ---: |
| 17 × 9 | 22 / 13 / 18 | 394,040 / 4,914 / 5,240 | 114,183 / 5,130 / 5,818 |
| 1,920 × 1,080 | 65,206 / 51,079 / 64,205 | 99,789 / 25,405 / 32,814 | 12,485 / 9,682 / 10,366 |
| 3,840 × 2,160 | 130,079 / 160,991 / 223,642 | 86,536 / 58,584 / 74,438 | 32,895 / 25,837 / 30,033 |

GPU device startup took 772,464 µs on Intel and 517,309 µs on NVIDIA. Both allocated a peak of
335,544,320 driver bytes. At 4K the trace recorded 33,191,176 upload bytes, 33,182,728 readback
bytes, four dispatches, six barriers, one submission and one wait on each adapter. Cold placement
must include device startup. A borrowed device avoids that cost for large resident batches.
