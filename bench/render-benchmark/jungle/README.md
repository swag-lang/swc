# Prism jungle fixture

This first-party Prism fixture generates a 216 × 120 m karst grove. A trail passes below eight
layered limestone outcrops and through three stands of trees, palms, ferns and mossy rocks.
The 45 independently read world cells share 16 original meshes. Broadleaf trees use 98,268
triangles each, palms 47,556, ferns 18,700, rocks 11,520 and the karst mesh 32,400. Creepers add
53,460 triangles per mesh. The placement cook distributes 17,207 instances, including ferns on
exposed shelves, broad-leaf rosettes near the trail and fallen wood.

`fixture.py` builds a self-contained GLB with no downloads or Python dependencies beyond the
standard library. Authored leaf pigments and vein masks share a texture. Its RGB describes
reflected and transmitted color, while its alpha reduces diffuse transmission at the thicker
veins. The leaves use `KHR_materials_diffuse_transmission` with opaque coverage and two-sided
shading. `PRISM_diffuse_transmission.directionality` concentrates some direct transmission along
the light's travel direction. Bark, soil and stone have relief normal maps. All images carry full
KTX2 mip chains.

`prismjungle` cooks the cell-local placements with `Prism.Scatter`, writes them and the catalog
into a `Prism.WorldPack`, and mounts that pack with `Prism.WorldStreaming`. Visible cells wait for
drawable geometry and textures. An extra column is prefetched along the route, and departed cells
are removed. Dense meshes use Prism's regular paged geometry path.

## Render the backlit portrait

Build the driver as shown below, then pass `--still` to capture `still.png`. It uses a fixed exposure, an AgX curve, low morning sunlight, shadows and
height fog. The view looks from below the canopy toward a limestone tower. Use `--allow-software`
for lavapipe. `--pack` lets the portrait and motion benchmark reuse the same cooked catalog.

## Run the benchmark

The timed route uses the Vulkan visibility buffer, daylight from the procedural sky, and shadows
by default. It fixes the target size and simulation step. Screen-space lighting, traced
reflections, GI and volumetric fog are excluded from the timed workload.
Pass `--wind` to evaluate branch bend and leaf flutter on the GPU at the fixed simulation
step. The catalog authors responses per vegetation mesh. The visible geometry and raster
shadows share the pose, including when a streamed level changes. The measured world update
sets the wind clock once per frame.

From the repository root, use a Release compiler and an absolute output directory outside the
checkout. The default route goes 156 m along the trail, turns through 180 degrees and returns to
its starting point. It measures 324 motion frames per run at 1280 × 720, in two runs. Use a fresh directory when changing the compiler or measuring cold caches.

```sh
export SWAG_PATH="$PWD"
"$compiler" build -d "$PWD/bench/render-benchmark/jungle" \
  --module-file "$PWD/bench/render-benchmark/module.swg" -n prismjungle -bc release \
  --out-dir "$bench/out" --work-dir "$bench/jungle-work"
python3 bench/render-benchmark/jungle/run.py \
  --driver "$bench/out/prismjungle" --output "$bench/jungle"
```

On Windows, pass `prismjungle.exe` to the same Python runner. Set `VK_DRIVER_FILES` if a particular
Vulkan driver must be selected. Leave the graphics device idle before measuring. The runner reports
the device identity and rejects known software adapters without `--allow-software`. Keep software
smoke results separate from hardware results. To send a fixture to another machine, first use
`--prepare-only`, then supply the copied `jungle.swagpack` with `--pack`. Match its SHA-256, the
resolution, the camera route and the render settings across machines. The next run reuses the shader
and geometry cook caches, and the report records whether each cache already had files.

The report records the full motion interval and rejects missing GPU samples. The per-frame GPU
interval runs from the first pass to the last and is distinct from CPU render time and host
submission time. Per-pass percentiles include every frame in which that pass ran. The cell trace
reports requests, removals, visible cells awaiting assets, synchronous placement reads, elapsed time
until assets become drawable, mesh and image loader bytes, cluster loads and releases, and peak
logical and retiring GPU residency. Filesystem caching is left to the host. Readiness time includes
queueing and any time spent waiting for a frame slot, so compare it with the frame count and GPU
profile. Stable residency and pipeline specialization determine whether a cold sample is suitable
for a particular comparison.

`report.json` holds the run summaries. The adjacent logs hold the individual frames and cell events.
Each run writes the backlit portrait outside the measured interval. Use
`--capture-every 1` for an additional replay with a PNG for each camera frame. Image readback is
restricted to that replay and the final still. `--validation` runs with the Vulkan validation layer.
For a short software run, use `--allow-software --width 480 --height 270 --mesh-error 6
--leg-frames 24 --turn-frames 8 --warm-frames 16 --repeats 1 --no-shadows`.

## Forest scale load test

The forest scenario builds rolling ground tiles and scatters the jungle's broadleaf trees,
palms, fern understory and rocks with the same seeds throughout the center of every pack.
The default packs cover 576 m and 3,072 m per side at a cell width of 24 m. Placements live
in individual on-disk cells. A small window and a large window over worlds of different
sizes therefore test different costs independently.

```sh
python3 bench/render-benchmark/jungle/forest.py \
  --driver "$bench/out/prismjungle" --output "$bench/forest"
```

The driver travels from the ground to the canopy and an aerial panorama, then returns to the
initial ground window. The default windows hold 25, 81 and 289 visible cells. The driver queues
the placement reads for the current and upcoming views, including a ring around each, on a shared
`WorldPackCellReader`. It registers and reveals ready cells in bounded batches. The final half of
each view holds the camera at its destination. The wind clock advances by a fixed step per frame.
The forest is placed around absolute coordinates of approximately 120 million meters and rendered
relative to its local origin.

The driver shares an activation budget of 4,096 placements and 1,000 µs across each update.
It keeps an existing level visible while preparing the replacement and discards preparation
when the route changes. The [CPU replay](../reports/cooking.md#budgeted-dense-cell-activation)
measures preparation, publication and removal separately for dense cells.

Each tree, palm, fern and rock has a distant mesh that shares the detailed mesh's placement and
materials. Trees keep their individual leaves and bend and flutter on the GPU. The distant meshes
sample the same leaf, trunk and rock shapes at a lower tessellation. The driver selects the mesh
by projected size, with a threshold band to avoid switching repeatedly near the boundary. It
keeps the previous mesh visible until the replacement is ready. `--no-proxies` measures the same
route and asset streaming with the automatically cooked levels of the detailed meshes alone.
Add `--masked-crown` to give the Emerald broadleaf an imported alpha-tested texture alongside
the opaque foliage of the other species. Its material carries a separate transmission texture.

The report records cell readiness, time spent consuming placement results on the render thread,
camera and shadow triangle counts, geometry pages and
texture bytes, logical residency and the Vulkan allocator's used, reserved and retiring bytes. It gives
per-view CPU, GPU and world-update p50, p95 and p99 for movement and for stationary frames with
every visible cell ready. It tests that the views draw geometry, settle within the configured
logical budgets, keep matching visible instance counts across pack sizes and release all streamed geometry
and textures on teardown. Geometry pages may remain cached during the replay. The pack, logs
and four images per run are under the output directory. Use `--no-captures` for timing runs.
Use `--cache-mode paired --repeats 3` to collect three pairs of runs for each pack size. Each pair
starts with empty Prism shader and geometry caches and then reuses them. The size comparison
pairs trials of the same cache state and flags a stationary CPU p95 increase over ten percent.

Wind and two 1024-texel directional shadow cascades are enabled by default. For a smaller software check, pass
`--allow-software --sides 128 --window 1 --frames-per-view 8 --warm-frames 8
--width 256 --height 144 --mesh-error 8`. Use a fresh output directory for a cold campaign.

A software pilot at density 0.2 used Mesa llvmpipe at 144 × 96, wind enabled and shadows disabled.
It compared 24- and 128-cell sides with a ground window radius of one, one cold and one warm
replay per size, and 12 frames per view. Both sizes settled at 320, 879, 2,831 and 318 visible
instances. Each replay finished all 48 samples, with 119 shader compilations cold and zero warm.
Four of eight matched stationary CPU comparisons exceeded the provisional 10% limit. These
single-trial software results leave the size effect on physical GPUs open.

## Measure the forest horizon

The horizon scenario cooks the positions, scales and species of the trees in the same forest
fixture. It projects their crowns onto a six-meter canopy grid, then bakes colored, wind-responsive
surface meshes at 96, 192, 384 and 768 m per tile. Crown color and local shading are baked to
independent mipmapped textures for each coarsest region, shared by its descendants. The coarser
levels filter the grid before meshing and store the maximum vertical
deviation from the 96 m tiles over the source lattice. Each level has 640 triangles per tile,
including skirts where levels meet. A separately streamed ground plane supports the canopy.

At runtime the benchmark requests those meshes as `Prism.HlodCell` values through
`WorldStreaming.prefetchHlod`. An adaptive cut uses the camera's pixel scale and distance to each
tile together with the stored error and hysteresis. Geometry streams by range from the canopy
pack. The coarsest tiles stay resident as a fallback. The previous cut covers the region until
all replacements are drawable. The benchmark checks complete coverage on every committed cut.

```sh
python3 bench/render-benchmark/jungle/horizon.py \
  --driver "$bench/out/prismjungle" --output "$bench/horizon" --side 128
```

The two runs compare the finest canopy tiles everywhere with the adaptive cut. Both cover
the same 3,072 m square, and use the same camera path. Wind and two
directional shadow cascades are on. `report.json` records camera distance, selected tile counts,
camera and shadow triangles, Vulkan allocation and render and streaming times. The stationary
timings use frames with a completed cut. Use `--adaptive-only` to run just the adaptive cut.
For a software run, pass `--allow-software --validation --width 256 --height 144 --frames 16 --error 1`.

Add `--junction` to capture a closer view after the adaptive run. It mounts the detailed forest
pack, requests the 16 original cells under one 96 m canopy tile and replaces that tile with the
ready cells through `WorldStreaming.advanceDetail`. The surrounding canopy cut stays visible.
The capture and transition are outside the horizon measurements. The baked canopy is a height
field for long views. Directional impostors preserve individual silhouettes at intermediate distances.

Add `--impostor-junction` to replay the same 96 m tile from the regional canopy through
streamed impostors into wind-animated geometry, then back out at another heading. The
runner bakes the fixture's trees, palms, undergrowth and rocks once for both shader modes.
Each pass through the impostor tier selects views from the original instance transforms.
The two projected-size boundaries have hysteresis. The outgoing tier stays active until
the replacement is drawable. The return views are requested while approach impostors
are still active, so shared images stay resident through the geometry leg. The surrounding
canopy cut and the common ground layer stay active throughout the junction.

The junction reports the camera and shadow triangle counts, texture residency and frames
waiting for replacement assets separately from the panorama timings. It saves a capture
at each stop. Pass `--forward` to exercise the forward rasterization path with the same
wind and shadow options.

```sh
python3 bench/render-benchmark/jungle/horizon.py \
  --driver "$bench/out/prismjungle" --output "$bench/impostor-horizon" \
  --adaptive-only --impostor-junction
```

## Travel through the full forest cut

Run `--forest-cut` to move from the overview into the forest, across the placement grid,
and back to the horizon. Each 96 m tile can retain its regional canopy, show directional
impostors or use wind-responsive geometry. Tiles compete by frustum coverage and distance.
The default foreground budget is four tiles, including at most one requested geometry tile,
with two nearby placement batches looked up ahead of the camera.

Placement payloads are read asynchronously from the forest pack. Each prototype shares padded
KTX2 albedo and normal atlases across its views, with independently readable mip levels. Depth
meshes stream only for the selected directions. They use the source's wind response in both the
camera and the shadow passes.

The first drawable data of a pending replacement gets priority within the upload budget. A tile
holds its place in the canopy quadtree until its replacement is drawable and its fade completes.
Ready foreground cells share a preparation budget per frame. A tile holds its current coverage
until all the placements of the incoming view or level are prepared.
Retiring tiles restore their canopy before they can merge into a coarser node. When the angle
changes, the tile requests another set only if the placements select different capture views.
The two sets overlap for a short ordered-dither fade after the replacement is ready.

```sh
python3 bench/render-benchmark/jungle/horizon.py \
  --driver "$bench/out/prismjungle" --output "$bench/forest-cut" \
  --side 128 --forest-cut 4 --frames 64 --validation
```

The report verifies coverage on every frame, foreground turnover, and release at the panorama.
It records placement payload bytes, geometry and texture reads, peak residency, transition
frames, camera and shadow triangles, and Vulkan render timings for each leg. It also reports
render and world-update times for the frames in which the camera moves. Use `--no-captures` to
skip image readback during validation. The foreground report records prepared placements per
frame and checks the 4,096-placement limit. It includes distributions for planning time, visited
and ranked tiles across both camera views, capture direction selections and bytes reserved by
the capture caches. Wind and shadows are
enabled by default. For a software replay, use `--allow-software --forward` and set a lower
resolution and density as needed.

A 192-frame software Vulkan replay covered all 1,024 cells on every frame. It promoted and
retired 16 tiles, refreshed seven directional sets and observed a preparation peak of 4,096
placements. The detailed junction kept coverage while revealing all 2,728 placements in its
16 child cells.

## Bake and check mesh impostors

The same baker handles the broadleaf at mesh 0 and the mossy rock at mesh 3 in the generated
forest catalog. The default pack contains 42 views from eight azimuths, five elevation rings
and two poles. Each view is two triangles and an independently streamed texture. The baked
color comes from a fixed sun and sky. Set `sunHour:` and `environmentIntensity:` to match
the bake to a scene. Each capture is cropped to its silhouette with a border for texture
filtering. Pass `atlas: true` to share a padded KTX2 texture across directions while keeping
its mip levels and the quad geometry independently streamable.

Pass `relight: true` to bake linear scene material data into sRGB albedo and tangent-space normal
atlases, and reconstruct a low-poly mesh from the capture depth. A view uses two triangles when
it is flat or up to 32 for relief. The regular masked material responds to scene lights and the
geometry casts shadows with the source wind response. This option uses KTX2 atlas mips and
requires a device with target texel readback.

```sh
swc run -f bench/render-benchmark/impostors/impostor-bake.swgs -bc release \
  --run-arg source: --run-arg /tmp/forest.glb --run-arg mesh: --run-arg 3 \
  --run-arg output: --run-arg /tmp/rock.swagpack

swc run -f bench/render-benchmark/impostors/impostor.swgs -bc release \
  --run-arg /tmp/forest.glb --run-arg 3 --run-arg /tmp/rock
```

Generate the input catalog with the forest fixture above. Change the index to 0 for the
broadleaf. The check bakes the asset, mounts it, requests the selected view and verifies the
silhouette after streaming. The previous view stays available until the replacement finishes
loading. The check then blends them with the standard world-streaming fade and writes
source and impostor PNGs for five views, including an angle between captures, a view near
the upper pole and a view with one quarter of the close view's projected height. The log
gives source triangle counts, silhouette intersection over union, time to cell readiness
and resident streamed image bytes.

For a continuous test, bake the same crown with `atlas: true`, `relight: true` and
`azimuths: 8`. The sweep renders 61 backlit frames from yaw 0° to 45° at 256 by 256
and replays the same camera poses for the source mesh and three selection policies.
It compares an immediate nearest-view switch, the 0.16 s cell fade after the nearest
view changes, and a cell fade weighted by the angle between the two depth meshes.

```sh
swc run -f bench/render-benchmark/impostors/impostor.swgs -bc release \
  --run-arg sweep --run-arg /tmp/forest.glb --run-arg 0 --run-arg /tmp/tree.swagpack
```

The log gives mean and worst silhouette overlap, frames drawing both views, and
peak resident image bytes with both views prefetched. Silhouette step error is the
absolute difference between the two frame-to-frame mask changes, divided by the
number of pixels covered by any of the four masks. GPU percentiles use timestamps
from the timed sweep frames. The sweep writes no images.

A native Release run on llvmpipe over the generated Emerald crown used 1,658,592
resident image bytes with each policy. The three batches each reported 61 GPU samples.

| Policy | Two-view frames | Mean / worst mask IoU | Mean / peak mask step error | Software Vulkan p50 / p95 |
| --- | ---: | ---: | ---: | ---: |
| Nearest | 0 | 0.610 / 0.529 | 0.127 / 0.501 | 100 / 345 ms |
| 0.16 s cell fade | 9 | 0.610 / 0.530 | 0.128 / 0.472 | 32 / 81 ms |
| Angle-weighted cell fade | 59 | 0.582 / 0.525 | 0.128 / 0.456 | 60 / 219 ms |

The angle-weighted fade reduced the peak change from 0.472 to 0.456 relative to the
timed fade, with lower mean silhouette overlap and 50 more two-view frames. The
software timings varied between runs. Hardware costs and ground-shadow error need
separate measurements before choosing a replacement for the timed fade.

For a load check, pass two previously baked packs to the grid scenario. It places 16,384
billboards by default in 16 groups and switches all of them between two camera headings.
Append a grid side such as `--run-arg 512` for 262,144 billboards. The previous
views stay present until the new views are ready. Each completed cut requests two images,
regardless of the number of placements. The log records camera and shadow triangles, image
residency and frames to readiness.

```sh
swc run -f bench/render-benchmark/impostors/impostor.swgs -bc release \
  --run-arg grid --run-arg /tmp/tree.swagpack --run-arg /tmp/rock.swagpack --run-arg /tmp/impostors
```

To place an impostor, mount it with `Impostor.mount`. For a perspective view, pass the eye
and the placement's inverse transform to `Impostor.selectEye`. For an orthographic view, pass
the mesh-local direction to `Impostor.select`. Use the chosen index relative to the mount's
first mesh and keep the
source instance transform. Prefetch the replacement cell and wait for its geometry and
texture before switching. Packs can be shared across cells and between vegetation and
other scene objects. View selection uses the nearest capture. Relit depth views follow scene
lighting. Depth-aware angular blending and light-facing shadow selection remain open.
