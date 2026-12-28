# Water benchmark

Run from the repository root with its release compiler. This example advances Alder Lake for 72
frames at 24 Hz, with 4× MSAA and a 1,920 × 1,080 target. `--measure` skips image readback and PNG
writes. Use the same dimensions, shot and frame count for comparisons.

```sh
swc run -f bench/render-benchmark/water/water-preview.swgs -bc release \
  --run-arg std/modules/prism/tests/fixtures/gltf/alder-lake.gltf \
  --run-arg /path/to/benchmark-output \
  --run-arg lake --run-arg 1920 --run-arg 0 --run-arg 72 --run-arg=--measure
```

`water-renderer` identifies the adapter and driver and marks software renderers. `water-settings`
records the shot, output dimensions and sample count. `water-quality` reports the preset shared
by the preview renderer and shallow-water solver. `water-frame-us` reports solve time, texture
update time including packing and upload, spray time, render submission, the graphics queue wait
and the whole frame. The wait includes a queue signal submitted after the render. Frame zero draws
the warmed simulation without advancing it. `water-completed-ms` identifies GPU samples by their
completed profiler frame index, which can lag the CPU frame number.

`water-grid` records the solver dimensions and cell spacing. `water-upload-us` breaks down
the texture update into interpolation, state packing and half conversion, curvature, wetness,
and the host time spent inside device writes. The last column counts logical bytes handed to
the device. The device-write column includes any synchronous wait inside the write call.
The graphics queue wait is still reported with the whole frame.

At 128 × 72 with 4× MSAA on lavapipe, the following median CPU durations in microseconds
exclude the initial draw and the first update. Tern Inlet used cadence-independent stepping
with wetness. The earlier Alder Lake run advanced to each frame time and disabled wetness.

| Fixture | Grid | Interpolate | Pack state | Curvature | Wetness | Device writes | Bytes per update |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Tern Inlet beach | 166 × 170 | 44 | 665 | 321 | 257 | 104 | 677,280 |
| Alder Lake | 136 × 136 | 0 | 541 | 97 | 0 | 72 | 295,936 |

Omit `--measure` to save the animated frames. Repeat a held ocean view with a shot from the static
preview list, such as `ocean`, and give a positive timed-frame count with zero animation frames. The
script saves one image before timing the held state. The repeated frames wait for the queue without
copying the target. For a held breaker, pass a timed-frame count and an animation-frame count with
`breaker --measure`. The held runs compare the height field and the fitted crest at the last
displayed state.

## Capturing a single frame

Capture the last frame of the Tern Inlet beach shot with `--snapshot`. The `water-snapshot` row
reports solved time, displayed time and any time left in the physics queue.

```sh
swc run -f bench/render-benchmark/water/water-preview.swgs -bc release \
  --run-arg std/modules/prism/tests/fixtures/gltf/tern-inlet.gltf \
  --run-arg /path/to/benchmark-output \
  --run-arg beach --run-arg 960 --run-arg 0 --run-arg 25 --run-arg=--snapshot
```

Animated shots run whole CFL substeps with a bounded catch-up budget. The surface interpolates
depth, discharge and transported foam between the last two solved states. Wet marks update on
the physical clock. The interpolated texture needs 16 additional CPU bytes per cell while in use.

Breaker shots fit the crest, entrain foam and update spray once per completed substep.
The fitted crest and spray sprites use the surface's display fraction. Sprites born
at the step end appear at that endpoint. Expiring sprites follow their fading path up to their
lifetime. Select `spray-detail` for a close view of the droplets. The `water-spray` row reports
emitted, physically active and displayed droplet counts.

## Shallow-water solver baseline

The native standing-wave test measures three periods in a closed 9.6 m basin at 0.25 m resting
depth. Run it in Release to time the volume-accounted solver alone, excluding initialization and
diagnostic sampling. The other shallow-water tests check conservation and compare the reported
boundary fluxes with the exact fluxes of uniform axial and diagonal flows.

```sh
PRISM_SHALLOW_MEASURE=1 python3 tools/tool.py std test prism -bc release --test-file /functional/shallow
```

One Linux run on an AMD EPYC 7763 gave the following substep counts and total solver times in ms.

| Cadence | 16 cells | 32 cells | 64 cells | 128 cells |
| --- | ---: | ---: | ---: | ---: |
| 24 Hz | 885 / 2.03 | 885 / 3.69 | 1,326 / 12.06 | 2,208 / 37.55 |
| 60 Hz | 1,104 / 2.31 | 1,104 / 4.52 | 1,104 / 9.02 | 2,208 / 38.68 |
| 120 Hz | 2,208 / 4.79 | 2,208 / 11.35 | 2,208 / 22.27 | 2,208 / 38.62 |

At 60 Hz, these four resolutions retained 30.73%, 56.92%, 77.47% and 88.07% of the initial mode
after one period. At 32 cells, 24, 60 and 120 Hz retained 19.18%, 18.41% and 16.98% after three
periods. The first zero-crossing error stayed below 0.62% of a period and relative volume drift
below 0.0000005 at 32 cells across those three cadences.

The adaptive clock, driven by 60 Hz frame arrivals, used 827, 827, 961 and 1,923 substeps at
16, 32, 64 and 128 cells. At 32 cells it retained 58.00% after one period and 19.42% after three.
The forced channel also gives identical depth, discharge, foam and wetness at common solver times
under 24, 60 and 120 Hz arrivals and jitter including a 710 ms delay.

## Limited shallow-wave reconstruction

`UltraHigh` and `Reference` use limited quadratic face values for free surface and discharge
with a two-stage Runge–Kutta flux update. Closed walls use a reflected exterior state. Near
dry fronts, steep bed steps and open boundaries, the hydrostatic flux uses the original
cell values. A negative depth or nonfinite state in the trial update causes both directions to
rerun from the original state with the first-order flux. `Low`, `Medium` and `High` use
the first-order scheme. Reconstruction needs one extra CPU grid of 16 bytes per cell.

On Tern Inlet's 166 × 170 grid, the median solver time over eight warmed frames at 24 Hz
was 10.2 ms with the first-order scheme and 36.8 ms with reconstruction. Both runs used the
same beach shot and frame clock on lavapipe at 128 × 72 with 4× MSAA.

The 60 Hz standing-wave test gave these median solver times across five native Release runs on
the same Linux AMD EPYC 7763 host. Phase error is the absolute error of the first zero crossing,
as a fraction of a wave period.

| Flux update | Cells | Solver ms | Retained at one period | Retained at three periods | Phase error |
| --- | ---: | ---: | ---: | ---: | ---: |
| First order | 32 | 5.21 | 56.92% | 18.41% | 0.1209% |
| First order | 64 | 9.82 | 77.47% | 46.51% | 0.0213% |
| Reconstructed | 32 | 11.44 | 99.42% | 98.25% | 0.0229% |
| Reconstructed | 64 | 21.13 | 99.94% | 99.79% | 0.0039% |

Run `python3 bench/render-benchmark/water/standing-wave-model.py` with NumPy to isolate the
flux, time integrator and wall changes in a double-precision flat basin. The 32-cell baseline
retains 56.92% of the mode after one period. HLL on the same constant states and Euler steps
retains 56.96%, and SSP-RK2 on the original flux retains 53.98%. Linear reconstruction with
Euler grows the 64-cell mode to 111.96% after three periods. With SSP-RK2, the quadratic
reconstruction and mirrored walls retain 98.24% after three periods at 32 cells. This model
covers fully wet one-dimensional flow. The native tests also check non-flat beds, dry fronts,
inlet and outlet budgets, and foam transport.

To capture the Alder Lake disturbance at the reference preset, run the lake shot through
frame 64.

```sh
swc run -f bench/render-benchmark/water/water-preview.swgs -bc release \
  --run-arg std/modules/prism/tests/fixtures/gltf/alder-lake.gltf \
  --run-arg /path/to/benchmark-output \
  --run-arg lake --run-arg 960 --run-arg 0 --run-arg 65 --run-arg=--snapshot
```
