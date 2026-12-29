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


## Windowless resident stencil

`resident.swgs` repeats a one-neighbor unsigned stencil. Each pass reads the next input
element, wrapping at the end of the array, and adds seven. The device uploads the immutable
input once and alternates between two working buffers. Each sample starts from that same
input. The host checks every result against the shifted input plus seven times the pass count.

Run the same element and pass counts in fresh processes. The defaults are 16,384 elements
and eight passes. The accepted ranges are 1 to 1,048,576 elements and 1 to 64 passes.

```text
swc run -f bench/parallel-compute-benchmark/resident.swgs -e native -bc release --run-arg cpu --run-arg 8193 --run-arg 8
swc run -f bench/parallel-compute-benchmark/resident.swgs -e native -bc release --run-arg gpu --run-arg 8193 --run-arg 8 --run-arg timing
```

The CPU command uses the native pool with explicit CPU placement and works without Vulkan
or a display. Use `serial` in place of `cpu` to measure the same stencil in a serial loop. The strict GPU command requires an integrated or discrete Vulkan adapter.
Set `SWAG_VULKAN_ADAPTER` to choose it. For shader parity through the emulator, select
`softgpu` with a small count. To admit a software Vulkan implementation, select `vulkan`
and point the loader to its ICD manifest. The reported adapter class and identity distinguish
these runs from hardware measurements.

```sh
swc run -f bench/parallel-compute-benchmark/resident.swgs -e native -bc release --run-arg softgpu --run-arg 13 --run-arg 3 --run-arg timing
VK_DRIVER_FILES=/path/to/lvp_icd.json swc run -f bench/parallel-compute-benchmark/resident.swgs -e native -bc release --run-arg vulkan --run-arg 8193 --run-arg 8 --run-arg timing
```

The host timer stops at usable output. The first call includes pipeline preparation. The
20 warm calls reuse the device, pipeline and resident buffers. Startup and setup, including
the one-time input upload, are reported separately and included in the cold total. Input
generation, output sentinel writes and result verification are outside the timed interval. The Vulkan row also
reports peak allocated driver bytes, including allocations beyond the three resident buffers.

Append `timing` on a device run to request device timestamps. Their interval covers the
recorded batch, including the terminal copy. The host timing includes command recording
and the existing wait and readback. Queue percentiles use only samples marked `Measured`
and report their sample count. Unavailable timings print as `n/a`. Without `timing`, the
benchmark records no timestamp commands. Use `SWAG_GPU_VALIDATION=1` for a separate
correctness run with a Vulkan validation layer.

Each resident sample verifies one recorded buffer copy, one submission and one wait. The
trace reports actual dispatches and barriers and the final copy's command index, buffer
handles and half-open byte ranges. With 8,193 elements, the terminal copy reads and writes
the range `[0,32772)`. There is no host copy between passes.

### Repeated measurements on the same adapters

Run the sampler once on the selected host after building its checkout-local compiler.
It builds the benchmark executable once, then starts a fresh process for each cold
sample. Use adapter-name substrings from the host. This example selects the Intel and
NVIDIA devices on the Windows laptop used for the Fluid measurements below.

```text
python bench/parallel-compute-benchmark/resident.py --adapter Intel --adapter NVIDIA --cold-runs 20 --elements 8193 --passes 8 --validate
```

The two paths run the same stencil SPIR-V. `resident` uploads the immutable input
during setup, keeps intermediate buffers on the device, and waits for one final copy.
`sync` uses a cached `ComputeContext` pipeline and uploads, copies and waits on every
pass. Both verify every output word. The default strict backend requires a physical
integrated or discrete adapter. Select `--backend cpu` for the native pool,
`--backend serial` for a serial loop, `--backend softgpu` for the simulator, or
`--backend vulkan` to admit a software Vulkan ICD. Use `--path resident` or `--path sync` to select one device path.

Each output line is a JSON record. Host cold timings include device open, setup and
the first completed stencil. Each process contributes twenty warm measurements to
the warm distribution. Both use nearest-rank p50 and p95. The timing starts inside the
compiled program. The process does not own the operating system or driver caches.
Transfer bytes are the logical host uploads and recorded buffer copies. Resident
upload bytes are charged once at setup. `copy_bytes` includes all copies in a sample.
The allocation high-water mark covers the Vulkan device wrapper’s allocations over
the entire process, including reserved memory blocks.

Queue timings come from the graphics submissions. The synchronous row sums the
individual intervals only when every pass has a measured interval. The report
counts disabled, unsupported and unavailable samples separately. Use
`--no-queue-timing` for a run without timestamp commands. `--validate` runs one
additional parity check per measured path after sampling, with Vulkan validation
enabled. Timing processes disable the application’s validation option and clear Vulkan
loader settings that force validation layers on. Reports identify the driver and adapter,
and give the benchmark error for failed or refused runs.

For a separate validated device check without the sampler, set
`SWAG_GPU_VALIDATION=1` and append `--run-arg check` to the existing device command.
Append `--run-arg sync` for the synchronous path.


### Linux Cloud reference

Twenty fresh processes per path ran 8,193 elements and eight passes on Linux 6.18.64,
with five Intel Xeon Platinum 8573C vCPUs. The Vulkan device reported `llvmpipe`
with LLVM 19.1.7. Each process contributed 20 warm samples. Host times to usable
output are in microseconds.

| Path | Cold p50 / p95 | Warm p50 / p95 | Source upload / copy bytes | Submits / waits | Peak driver bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Serial CPU | 77 / 335 | 44 / 166 | 0 / 0 | 0 / 0 | N/A |
| Native CPU pool | 991 / 3,669 | 45 / 165 | 0 / 0 | 0 / 0 | N/A |
| Lavapipe resident | 66,697 / 132,920 | 1,183 / 2,039 | 32,772 / 32,772 | 1 / 1 | 134,217,728 |
| Lavapipe synchronous | 77,567 / 233,847 | 4,789 / 13,396 | 262,176 / 262,176 | 8 / 8 | 134,217,728 |

Both Lavapipe paths passed a separate full-output run with the Vulkan validation layer.
Use physical adapter measurements to calibrate GPU placement.


## Fluid pressure

The shader showcase also runs the 480×270 pressure grid offscreen. Each invocation uses a
fresh Vulkan device and runs one first sample followed by 20 warm samples. Run once with
each pressure iteration count. The commands require a physical adapter and leave Vulkan
validation off for the timing run.

```text
swc run -f examples/scripts/shaders.swgs -e native -bc release --run-arg benchmark-fluid --run-arg 23
swc run -f examples/scripts/shaders.swgs -e native -bc release --run-arg benchmark-fluid --run-arg 24
```

The first timed sample starts after the initial textures are ready and includes pipeline
creation. Warm samples continue from the preceding pressure field. Host times cover
recording, submission and completion. GPU timestamps include the pressure passes and
the clear of the 1×1 Canvas target. When timestamp support is absent, the row reports
`gpu_timestamps=false` and zero GPU timing fields. Intervals that span a timestamp
counter wrap are excluded from GPU percentiles. The final texture is read and checked
after timing. The row counts barriers and confirms zero copies, one submission and one wait
per measured frame.

Run the separate permanent correctness fixtures with `SWAG_TEST_FLUID_VULKAN=1` and
`SWAG_TEST_FLUID_TRACE=1`. Set `SWAG_VULKAN_ADAPTER` consistently for correctness and timing.

```text
swc test -f examples/scripts/shaders.swgs -e native -bc release
```


### Physical Fluid baseline

Revision `7ac94f49e06ed442628d1d524f4082544a1f34c8`, native Release on Windows 11 build 26300.
Intel Iris Xe driver 32.0.101.5768 and NVIDIA RTX 4050 Laptop driver 32.0.15.5599. Each time is
a first call, warm median and warm p95, in milliseconds over 20 warm samples. A parallel test
run was active on the host. Use these times as indicative measurements.

| Device | Rounds | Host first / p50 / p95 | GPU first / p50 / p95 | Barriers |
| --- | ---: | ---: | ---: | ---: |
| Intel Iris Xe | 23 | 35.071 / 2.064 / 2.753 | 1.552 / 1.549 / 2.130 | 46 |
| Intel Iris Xe | 24 | 10.089 / 3.918 / 6.650 | 1.798 / 1.796 / 2.330 | 48 |
| NVIDIA RTX 4050 Laptop | 23 | 40.319 / 0.431 / 0.500 | 0.191 / 0.182 / 0.183 | 46 |
| NVIDIA RTX 4050 Laptop | 24 | 7.931 / 0.765 / 12.272 | 0.200 / 0.189 / 0.190 | 48 |

Every row used 480 × 270 logical cells, one submission, one host wait and zero frame copies.
At `44ecfef3f3`, the offscreen Vulkan validation fixture and all six scenes passed on both physical devices.
