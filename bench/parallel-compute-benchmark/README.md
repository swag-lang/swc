# Affine parallel fill benchmark

The probe computes the same `100 + 3*i` in a serial loop, the default native pool, strict
`#gpu`, and scoped Auto. Every sample verifies the full output and the first word outside
the requested range. The destination is filled before the timer starts. The timer stops
when the host can read the complete result.

Build the checkout-local compiler with `python tools/tool.py swc`. Run each mode in a
fresh process from the repository root, using the same element count. Counts from 1 to
1,048,576 are accepted.

```text
swc run -f bench/parallel-compute-benchmark/affine.swgs -e native -bc release --run-arg serial --run-arg 1048576
swc run -f bench/parallel-compute-benchmark/affine.swgs -e native -bc release --run-arg pool --run-arg 1048576
swc run -f bench/parallel-compute-benchmark/affine.swgs -e native -bc release --run-arg startup
swc run -f bench/parallel-compute-benchmark/affine.swgs -e native -bc release --run-arg gpu --run-arg 1048576
swc run -f bench/parallel-compute-benchmark/affine.swgs -e native -bc release --run-arg auto --run-arg 1048576
```

The `startup` command times a single Vulkan device open and prints the adapter and driver
identity. Use it with the same `SWAG_VULKAN_ADAPTER` selection as the strict GPU and Auto
runs. Strict GPU samples include the device open and close on every fill. The first
sample is followed by 20 warm samples with nearest-rank p50 and p95. Use the actual
requested host and adapter for performance reports. Keep software Vulkan checks and
physical GPU timings in separate records.

The unprofiled Auto command uses the CPU. To test measured placement on the selected
host, pass eight comma-separated integers as one program argument.

```sh
swc run -f bench/parallel-compute-benchmark/affine.swgs -e native -bc release --run-arg auto --run-arg 1048576 --run-arg "$SWAG_AFFINE_PROFILE_VALUES"
```

Set `SWAG_AFFINE_PROFILE_VALUES` from measurements for this workload and device. The
fields follow this order.

1. Native fill elements per millisecond.
2. GPU fill elements per millisecond.
3. Readback bytes per millisecond.
4. Device startup in microseconds.
5. Uncached pipeline creation in microseconds.
6. Submission and wait cost in microseconds.
7. Host work threshold in elements.
8. Device memory budget in bytes. Zero leaves budgeting to the device.

Measure the components separately for a profile. The end-to-end GPU samples already
include setup, execution and transfer. An Auto fill can open lazily after its first GPU
selection. Subsequent samples in the scope can reuse that device and pipeline. The row
reports the actual first path, counts of warm CPU and GPU samples, total completed
readback bytes, measured Auto startup and the scope state. A startup attempt with an
unavailable driver can be followed by successful CPU results in the same scope.
