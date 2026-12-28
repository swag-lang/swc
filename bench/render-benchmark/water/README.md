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
records the shot, output dimensions and sample count. `water-frame-us` reports solve time, texture
update time including packing and upload, spray time, render submission, the graphics queue wait
and the whole frame. The wait includes a queue signal submitted after the render. Frame zero draws
the warmed simulation without advancing it. `water-completed-ms` identifies GPU samples by their
completed profiler frame index, which can lag the CPU frame number.

Omit `--measure` to save the animated frames. Repeat a held ocean view with a shot from the static
preview list, such as `ocean`, and give a positive timed-frame count with zero animation frames. The
script saves one image before timing the held state. The repeated frames wait for the queue without
copying the target. For a held breaker, pass a timed-frame count and an animation-frame count with
`breaker --measure` using the argument order above. Add `--spray` to measure a supported breaker
shot with its particles active.
