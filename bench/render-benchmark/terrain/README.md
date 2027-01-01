# Terrain rendering fixtures

These two deterministic landscapes use the streamed terrain path in Prism. The alpine basin has a
glacial valley, sharp ridges and elevation-dependent snow. The canyon has incised channels,
terraces and exposed strata. The generator layers relief at several spatial frequencies and filters
it by the grid spacing of each cascade.

The aerial views cover 16,384 by 16,384 meters across four independently cooked regions, with
8-meter finest samples. Both axes have an absolute grid offset of 256 million meters. The overview
and closer cameras lie on different sides of a region boundary. Each capture rebases the render origin
around its camera and waits for the streamed cut and traced proxies to settle.

The ground views use two 128-meter crops of those same height fields. At 1.6 meters above the ground,
the camera sees a 12.5-centimeter terrain grid and shared displaced stone meshes. The alpine
crop also contains grass. Instanced gravel is attached to the sampled triangles and streamed in 8-meter cells.
Three streamed material maps describe the mineral surface. Base color and tangent normals share
the height field that the parallax shader reads from the metallic-roughness map.

| Landscape | Wide view | Closer view | Ground view |
| --- | --- | --- | --- |
| Alpine basin | [Overview](reference/alpine-overview.png) | [Valley](reference/alpine-detail.png) | [Ground](reference/alpine-ground.png) |
| Incised plateau | [Overview](reference/canyon-overview.png) | [Canyon](reference/canyon-detail.png) | [Ground](reference/canyon-ground.png) |

Each ground capture settled with 37 terrain tiles and traced proxies. The alpine and canyon crops
contain 2,019 and 2,051 streamed placements respectively.

## Reproduce the captures

Build from the checkout root with the Release compiler. Give the fixture an external output directory.
The two aerial scenes and the ground crops use about 990 MiB of local storage for streamed data. Use a
fresh directory after changing the generator or cook settings.

```sh
output=$(mktemp -d)
compiler="$PWD/tools/compiler/swc/.output/release/swc"
"$compiler" build --directory "$PWD/bench/render-benchmark/terrain" \
  --module-file "$PWD/bench/render-benchmark/module.swg" --artifact-name terrainviews \
  -bc release --out-dir "$output/bin"
"$output/bin/terrainviews" "$output/views" both 720
```

Select `alpine` or `canyon` for all views of one landscape, `wide` for the four aerial views, or
`ground` for the two eye-height views. The third argument sets the width of the 16:9 images.
The references use the Linux CPU device, a procedural sky, cascaded sun shadows and three diffuse
GI cascades. The aerial views also use distance haze.

The fixture checks the 160-tile cap, the limit of 16 new requests per update and the residency budgets
of 32 MiB for terrain vertex and index buffers and 4 MiB for streamed textures. The ground views
further restrict the terrain cut to 40 tiles. Each capture checks that it drew geometry and shadows
and had traced proxies. The log records the visible cut, triangles, proxies and asset residency.

The [functional displacement fixture](../../../std/modules/prism/tests/cases/functional/displacement.swg)
compares native and shader-generated positions and normals on a shared-edge mesh, then compares
parallax with the effect enabled and disabled in forward and visibility-buffer rendering.

## Continuous flight with layered terrain

The `flight` scene follows one camera down a glacial valley from 259.55 meters above the ground
to 1.55 meters. The camera crosses the boundary of two independently cooked 1,024-meter terrain
regions in the same world. Both regions use one palette of meadow, gravel, bedrock and snow,
with separate color, normal and height-roughness textures and triplanar projection.
The sampler paints the palette from elevation, slope and drainage. Two broad albedo bands and a
smooth UV warp vary the surface between texture repeats. The cook preserves their phase across
region boundaries. Displaced rocks and grass use the cooked terrain triangles and painted
materials as scatter receivers. The camera brings its near clip plane closer while keeping the
same panoramic radius.
The capture checks the terrain cut, geometry and texture budgets, the drawable layer
textures, shadows, traced proxies and passage across the region boundary.

```sh
"$output/bin/terrainviews" "$output/flight" flight 320 48
ffmpeg -framerate 24 -i "$output/flight/frame-%d.png" \
  -vf "pad=ceil(iw/2)*2:ceil(ih/2)*2" -c:v libx264 -pix_fmt yuv420p "$output/flight.mp4"
```

The flight writes numbered PNGs at 24 steps per simulated second and accepts 12 to 360 frames.
It holds the final pose for up to twelve frames for streaming and probe updates. Use the CPU
renderer for repeatable images and streaming regression checks.

The streamed cut targets a 1.5-pixel geometric error. The view ranks the near-eye lattice and
the projected errors of every mounted region before spending the tile budget. Near the eye, the
GPU generates up to six patches with two or four times as many samples along each side. Each
patch starts on the original terrain and blends in up to 14 cm of relief from the material
height maps. The camera and shadows share the refined mesh. GI retains the streamed terrain
proxies.

The Swag flight uses a 0.16-second parent-child geomorph. Children enter on the parent's
triangles and animate their positions, normals and paint together. The reverse order restores
the parent. Both stages use the same cuts for the camera, depth and shadows, with cooked proxies
available for GI. Each log reports active groups and completed splits and merges.
Set `SWAG_PRISM_TERRAIN_GEOMORPH=0` to reproduce the earlier immediate cut.

Scatter cells prefetch detail meshes and streamable, directional impostors from four local packs.
Both representations share the same cell-local placements and sample the terrain triangles drawn
at their anchor, including during geomorphs. A coarse terrain cut can show the impostors within
its vertical error budget. Detail meshes wait for a closer cut. The shared
`WorldStreaming.advanceDetail` keeps the previous representation until its replacement is ready.
At a view change, the proxy requests the new direction before releasing the old one.

Set `SWAG_PRISM_TERRAIN_ROUNDTRIP=1` for the return to the panorama, preferably with 60 or more
frames. Use `SWAG_PRISM_TERRAIN_MACRO=0`, `SWAG_PRISM_TERRAIN_IMPOSTORS=0` or
`SWAG_PRISM_TERRAIN_SHADOWS=0` to isolate surface variation, scatter LOD or shadows.

Both flights below used Swag compute on the CPU with shadows and GI enabled. The split and
merge counts exclude the warm-up at the first pose.

| Flight | Resolution | Frames | Splits | Merges | Peak geometry | Peak textures |
| --- | --- | --- | --- | --- | --- | --- |
| Descent | 320 × 180 | 48 | 11 | 13 | 26.56 MiB | 1.31 MiB |
| Round trip | 224 × 126 | 72 | 25 | 25 | 27.76 MiB | 1.32 MiB |

The descent ended with 3,327 detailed instances, 2,510 impostors and 153 traced proxies.
The round trip reached 3,327 detailed instances and 4,399 impostors at their respective
peaks and returned both to zero at the panorama. Both flights cleared their terrain
geometry on teardown. The budgets were 28 MiB for geometry and 8 MiB for textures.

A separate 60-frame round trip at 192 × 108 exercised Vulkan on Mesa lavapipe with Khronos
validation and procedural pebble relief. It completed 17 splits and 19 merges
during the flight, returned both scatter representations to zero, and emitted no validation
messages.

| View | Swag CPU compute |
| --- | --- |
| Panorama | [Frame 0](reference/flight-panorama-swag.png) |
| Descent | [Frame 20](reference/flight-descent-swag.png) |
| Ground | [Frame 47](reference/flight-ground-swag.png) |

### Align ground cover to relief

The flight aligns meshes and directional impostors to the same published terrain surface.
Visible terrain tiles retain their base height lattices and the generated patches retain their
scalar relief samples. As a patch fades, both representations return to the base triangles of the
visible tile.

In one native Release fixture with 1,000 visible placements on an 8 m tile, the first alignment
took 109 µs. The four calls that moved instances during the retreat took 97–137 µs each.
The measurement covers the CPU placement update after terrain publication and excludes drawing and
the height readback. A call with the same published patch skips the placement loop.

A 40-frame descent at 160 × 90 on SoftGpu CPU with coarse anchors enabled reached 3,327
detailed instances and 4,382 impostors. The whole scatter update took 0.763 ms at the median,
3.022 ms at p95 and 8.322 ms at the maximum. These samples include requests, visibility
handoffs and alignment. The cut completed eight splits and twelve merges and stayed within
the geometry and image budgets. The run started with an empty shader cache and excluded
camera warm-up from the timings.

```text
ea46090b2fe8b818d9ee914497489fea7d5e5df04a50ffe4f25e2a5a9b2da459  flight-macro-0.terrain
90b95acd63c30c99c7cf875aeb9bf882a8533abcd00c74907b14de9b99ee12c8  flight-macro-1.terrain
```

### Measure streaming in flight

```sh
SWAG_PRISM_TERRAIN_TIMING=1 "$output/bin/terrainviews" "$output/flight-timing" flight 1920 96
```

The timing run records the frame interval, CPU jobs, CPU waits, GPU timestamps when available,
and the time spent updating terrain and scatter. It prints one line per submitted flight frame
after collecting the timestamps. A final untimed readback drains the submissions. The output
reports the device name, target size and internal render size. Use a width of 3840 for 4K.
Keep the mode, frame count, cache state and the hashes of the `.terrain` packs with the results.
The moving cut follows streaming readiness, so use these samples to measure free streaming.

Set `SWAG_PRISM_TERRAIN_TRACE=1` to enable timing and retain the individual CPU jobs and GPU
passes for each measured frame. The `flight-trace-frame`, `flight-job` and `flight-pass` lines
share the frame index with `flight-timing`; job and pass names end their lines. Jobs include
thread, parent, wait, critical-path and readiness information. GPU passes include their queue
and timestamp interval. The trace is printed when the flight exits, including after a reported
failure. Capturing it adds allocation and copying work, so use a separate timing run without
the trace for performance comparisons.

To diagnose a slow cell transition, set `SWAG_PRISM_WORLD_TRACE_US` to a positive threshold in
microseconds. `world-streaming-slow` reports slow cell show/hide operations and pipeline checks,
including the time spent publishing completed pipelines. `world-streaming-pipelines` separates
variant resolution from the final readiness checks and counts newly added renderer cache entries;
that count is not the number of native pipeline creations. Zero or an unset threshold disables the
trace. The output adds overhead and is intended for diagnosis, not timing comparisons.

The trace also prints `flight-warmup-step` for each initial camera update: wall-clock time in
terrain update and render, elapsed time since warm-up began, and streaming and triangle counters.
These are CPU-side call durations, not GPU completion times. Warm-up renders to 80x45 and begins
after scene setup; it is not time to the first complete frame. The default warm-up disables
shadows and fog, while the interactive pipeline mode keeps the flight's settings to exercise
those effects before measurement. The lines are printed after warm-up, separate
from the moving flight samples. The fixture fails if warm-up does not settle within 60 seconds;
set `SWAG_PRISM_TERRAIN_WARMUP_SECONDS` to a positive number to change that diagnostic timeout.

On Vulkan, `flight-device` adds the per-step changes in first-draw pipeline variants, blocking
shader compilations and pipeline preparation, adoption and publication, plus device memory and
budget denials. `frame_known` says whether the step was matched to a completed timing sample.
`dropped_jobs` on `flight-trace-frame` reports whether a frame's CPU trace is incomplete.

For a Vulkan comparison with the interactive view's material-pipeline policy, set
`SWAG_PRISM_TERRAIN_ASYNC_PIPELINES=1`. This enables shader fallbacks on the device and deferred
material pipelines on the renderer. The default keeps the exact, synchronous policy used by
the existing fixture. Compare the same camera path with separate cold caches and then with warm
caches; the fallback can temporarily change the image while exact shaders are still cooking.
The interactive mode waits for triangles and the device's pending fallback shader cooks before
ending warm-up. These counters do not prove that every surface or prepared pipeline is ready.
It reports frames with no drawn triangles or shadow casters in
`flight-coverage-summary`, and fails if those counts have not recovered by the last frame.
These are renderer counters, not a pixel-coverage test; inspect captured frames when diagnosing
a missing surface. The initial camera warm-up is outside the flight timings even with a cold cache.
`flight-scatter-summary` reports the peak and final numbers of placed objects and impostors and
the final counts of terrain-covered and ready cells. It also reports the peak number of cells
that were both covered and ready (`eligible`), how many eligible cells still had their detail
hidden (`waiting`), and the flight's actual elapsed time in microseconds, excluding warm-up.
With interactive pipelines, `SWAG_PRISM_TERRAIN_BUDGET_PIPELINES=1` also shares one activation
budget across cell transition pipeline requests in each update. It can delay the replacement while
keeping its proxy visible. A single request can exceed the soft budget; compare the same route,
caches, coverage and waiting counts with and without this option.
The path advances at 24 steps per simulated second and is not paced to wall time by default.
Set `SWAG_PRISM_TERRAIN_REALTIME=1` to wait for those deadlines, without delaying a late frame;
this lets background work progress on a real-time flight. Frame intervals in that mode include
the intentional waits and must not be used as unpaced frame-time measurements.
With tracing, `flight-scatter-step` gives those values for each update, including when a later
check fails. Its CPU timings split selection and requests (including proxy replacement), anchor
alignment, coverage checks, and visibility or fade handoffs. These extra measurements add
overhead; use a separate run without tracing to compare performance.

For a stationary opening without that warm-up, set `SWAG_PRISM_TERRAIN_COLD_START=1`.
It renders the requested number of frames with the flight's normal shadows, fog and raster
settings, prints `flight-cold-step` after the run, and exits without flying the moving route.
`elapsed_us` starts before the device opens and includes fixture setup and any missing pack
generation. The other durations are wall time in the terrain update, scatter update and render
calls; they do not wait for presentation. The counters include resource residency, missing
visible images, drawn and shadow triangles, Vulkan fallback pipelines whose exact shaders are
still cooking, and cumulative blocking shader compilations. They indicate progress, not complete
pixel coverage or presentation. The pending count does not include every prepared pipeline.
The camera is stationary and frames run unpaced, so compare cache states and timings only
with the same fixture, device, resolution, settings and frame count. A diagnostic run reports
the observations even if coverage is incomplete; inspect the counters before interpreting it.
Combining it with `SWAG_PRISM_TERRAIN_TRACE=1` also records CPU jobs and GPU passes for completed
profiler samples. The last submitted frames may not have reported their samples when it exits;
the tracing overhead means a separate run is needed for timing comparisons.

The flight selects patch density from projected relief and the geometry budget.
`peak_patch_bytes` includes buffers waiting for GPU retirement. `peak_patch_triangles`
counts drawn patch triangles. The `flight-topology` line reports the generated
topologies and index bytes, excluding warm-up.

A 40-frame descent at 160 × 90 on SoftGpu CPU compared the earlier fixed factor four
and the 2 px adaptive policy using identical packs and camera paths. Each run recorded eight splits, twelve merges and identical scatter
peaks. Both completed the geometry and texture budget checks and released the cut on teardown.

| Policy | Peak patch bytes | Peak patch triangles | Peak geometry bytes |
| --- | ---: | ---: | ---: |
| Fixed factor four | 14,048,568 | 198,144 | 27,227,736 |
| Adaptive, 2 px | 7,107,896 | 99,840 | 20,691,032 |

With the current defaults and the same route at 160 × 90, peak residency was 6,608,208
patch bytes and 20,619,264 geometry bytes. The cut reached 82,944 patch triangles with four
patches. It completed twelve splits and twelve merges.

The packs' SHA-256 values were
`ea46090b2fe8b818d9ee914497489fea7d5e5df04a50ffe4f25e2a5a9b2da459` and
`90b95acd63c30c99c7cf875aeb9bf882a8533abcd00c74907b14de9b99ee12c8`.
This run measures free-streaming residency. Matched silhouette, shadow and GPU timing
measurements are tracked in [the terrain backlog](../../../backlog/std.prism.geometry.md#stdprismgeometry098--adapt-near-terrain-subdivision-to-projected-relief).

### Compare visibility rasterizers

The flight selects compute rasterization when supported. To compare it to hardware rasterization,
run both modes in separate output directories:

```sh
for mode in hardware compute; do
  SWAG_PRISM_TERRAIN_VULKAN=1 SWAG_PRISM_TERRAIN_RASTER="$mode" \
    "$output/bin/terrainviews" "$output/flight-$mode" flight 400 30
done
```

The `hardware` and `compute` modes use the same camera, streamed cut, tessellation, sun
shadows, probe GI, and fog. Both shade the separate visibility buffer. Compute rasterizes
the small triangle groups and falls back to graphics rasterization for larger or clipped
triangles. Explicit modes require the requested device capabilities. Use `forward` to reproduce
the original forward path. Set `SWAG_PRISM_VALIDATION=1` when the Khronos validation layer
is installed.

The compute run counts only the terrain material. `terrain_compute` counts triangles
rasterized on the compute path, `terrain_samples` includes overdraw, and `terrain_tail`
counts triangles sent to the indexed graphics fallback. The flight requires compute work
and covered samples at the landing.

The published microraster baseline in `c669781394` uses Vulkan with Mesa lavapipe and
Khronos validation. It predates the material-height and scatter handoff changes above.
Each mode renders 30 frames at 400 × 225 on the same camera track. The streaming requests
remain asynchronous, so frames at the same camera pose can receive different tile cuts.
The last six frames hold the camera at the landing for a more stable comparison.

The Swag compute run ended with 22,140 terrain triangles and 37,852 covered samples in compute,
plus 3,551 terrain triangles sent to the graphics fallback. At the landing the scene had
110 requested terrain tiles, 110 traced proxies, and more than 1.6 million shadow triangles.
Peak residency was 24.2 MiB for geometry and 1.1 MiB for textures, with six refined patches.
The graphics run drew 478,788 camera triangles with six refined patches in its final frame.
The compute run drew 445,764 with three patches at the same pose. The two cuts include
different levels of detail.
