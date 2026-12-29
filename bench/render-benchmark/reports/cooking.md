# Prism CPU cooking measurements

The mesh and texture measurements use compiler version 0.1.1194.

Produced by [`bench/render-benchmark`](../README.md).

These are elapsed times on a Linux cloud host with a four-core CPU quota, using native
Release tests. The published Linux compiler used here did not discover the sibling test
directory. The runs used a temporary copy with the selected test sources and helpers
under the module source root. The test runner reused unchanged dependencies. No graphics
device was involved. Timings exclude compilation of the test programs.

## Incremental forest world packs

Native Linux Release cooks used the same generated GLB, seed and density at both sizes.
Each pair produced byte-identical packs and crown files. Peak RSS includes the process,
catalog, index and allocator. The live placement and crown arrays reserved at most 23,884
bytes in the incremental cook at either size. The index is tracked separately.

| Cells per side | Placements | Pack index | Buffered peak RSS | Incremental peak RSS | Buffered elapsed | Incremental elapsed |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 24 | 97,645 | 83,043 B | 183.6 MiB | 147.7 MiB | 1.45 s | 0.64 s |
| 128 | 2,777,785 | 1,964,195 B | 850.3 MiB | 147.8 MiB | 6.29 s | 4.66 s |

The incremental writer compresses each chunk as it arrives and holds the payload on disk
while assembling the index. The final file replaces its target in a single rename. The elapsed
times are single runs with three runtime workers on a Linux cloud host.

## Compact world placement records

The paired native Release packs used the same catalog and batches of 1,000 varying rotations,
scales and elevations in 24 m cells. Compact records store 24 bytes each before chunk compression.
The reader visited all cells in a permuted order from the same host filesystem. Each read and
decode time includes opening and decompressing cell ranges. The maximum resident placement
payload during the sequential traversal was 68,000 bytes for a decoded cell in either format.

| Placements | Full pack | Compact pack | Decoded bytes | Full read and decode | Compact read and decode |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000,000 | 76,355,523 B | 39,469,022 B | 68,000,000 B | 2.96 s | 3.61 s |
| 10,000,000 | 593,807,299 B | 224,927,710 B | 680,000,000 B | 31.69 s | 32.94 s |

The placement test checks tilted trees at scale four and a 15 m crown point. Horizontal error
is within 0.5 mm and crown displacement stays below 8 mm. The affine path preserves transforms
for cells with nonuniform scale. The synchronous and asynchronous results agree at shared edges
and through an origin shift.

## Scatter preparation and extraction

The seed was 91, with the generated forest GLB and zero frames. Both paths emitted identical
placement hashes on every case, including a separate conversion to cell records at one million
placements. Vulkan used Mesa llvmpipe with LLVM 19.1.7. Each row is one matched pair of runs.
Peak process RSS includes extraction. GPU waits include execution and the device copy.

| Placements | CPU preparation | Vulkan preparation | CPU extraction | Vulkan extraction | CPU / Vulkan peak RSS | Dispatches | Sample readback | Placement hash |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 100,000 | 46.1 ms | 27.9 ms | 332 ms | 55 ms | 67 / 134 MiB | 1 | 1.6 MB | `17319859408760556722` |
| 1,000,000 | 123 ms | 188 ms | 483 ms | 709 ms | 384 / 456 MiB | 4 | 16 MB | `6358876681821462992` |
| 10,000,000 | 2.77 s | 2.94 s | 12.91 s | 16.40 s | 3,082 / 3,083 MiB | 39 | 160 MB | `5318597379414943089` |

The ten-million compute run spent 1.60 ms planning, 1.01 ms in device setup, 23.55 ms submitting,
921.25 ms waiting and 1.71 s building transforms. Mapping completed readbacks took 38 µs. The
shader accounted for 455.19 ms of the wait and each scale uploaded 36,864 bytes of spans. A run
at 262,143 placements dispatched once and one at 262,145 dispatched twice. On the fixed 128 m
square, densities 0.5, 2, 16 and 96 requested 4,529, 18,116, 144,932 and 869,594 placements. The
last case emitted 200,000 under the cap. A separate million-placement cell conversion hashed
to `16104059222620586439` on both paths and produced 68 MB of records. The extract stage dominated
the largest case. Discrete and integrated GPU throughput require their own measurements.

## Forest spacing across 24 m cell boundaries

The 128-by-128 forest cook produced 447,078 unspaced crowns. Of the 18,204 pairs within one
metre, 1,129 crossed the original cell grid. Four offset grids crossed 1,096 to 1,168 pairs.

A second native Release replay used the same terrain and six canopy prototypes with unit-scale
radii between 0.44 and 0.59 m. The density was 0.047 placements per square metre and the cap was
26 placements per cell. Each seed used the same candidate stream for the two spacing settings.
An independent spatial pass over the emitted transforms found zero prohibited pairs for both
seeds, including pairs belonging to different cells.

| Seed | Spacing | Candidates | Emitted | Spacing rejects | Cap rejects |
| ---: | --- | ---: | ---: | ---: | ---: |
| 39 | Off | 447,075 | 425,984 | 0 | 21,091 |
| 39 | On | 447,075 | 418,209 | 22,269 | 6,597 |
| 93 | Off | 447,247 | 425,984 | 0 | 21,263 |
| 93 | On | 447,247 | 418,175 | 22,342 | 6,730 |

## Publishing streamed cell visibility

Short Linux Release runs repeatedly showed and hid a prefetched cell containing one shared
mesh. The program ran on a CPU device. Each result is the median of 27 timed visibility
changes after warmup, with the two versions interleaved.

| Placements | Add per instance revision | Add per cell revision | Remove per instance revision | Remove per cell revision |
| ---: | ---: | ---: | ---: | ---: |
| 1,000 | 115 µs | 100 µs | 15 µs | 12 µs |
| 10,000 | 1,794 µs | 1,176 µs | 154 µs | 123 µs |
| 100,000 | 17,910 µs | 17,879 µs | 2,434 µs | 2,150 µs |

The cell publishes one placement revision and trims free tail slots once per hide. Every slot
still has its normal change record. A single cell at 100,000 placements exceeds the 16.67 ms
frame budget during insertion, so this batch path leaves per-frame preparation budgeting open.

### Budgeted dense cell activation

Run the [activation benchmark](../activation/worldactivation.swgs) with a native Release compiler.
It registers one prototype and 100,000 placements, as one cell or 100 independent cells. The
`immediate` run publishes all cells in one update. The `staged` run shares a budget of 4,096
placements and 1,000 µs per update. It verifies the complete instance count at every publication.

```sh
"$compiler" build -f bench/render-benchmark/activation/worldactivation.swgs -bc release \
  --out-dir "$bench/activation"
"$bench/activation/worldactivation" immediate 1 101
"$bench/activation/worldactivation" staged 1 101
"$bench/activation/worldactivation" immediate 100 101
"$bench/activation/worldactivation" staged 100 101
```

These are elapsed times on the Linux cloud host with the process pinned to one logical CPU.
Each warm sample is the worst update of one burst. Activation includes preparation and
publication. Prefetch and removal are timed separately. The first burst is the cold sample.

| Cells | Path | Prefetch | Cold peak | Warm peak p50 / p95 / p99 | Warm frames to complete p50 / p99 | Warm removal p95 | Peak process RSS |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Immediate | 10.65 ms | 116.30 ms | 17.25 / 30.09 / 144.99 ms | 1 / 1 | 6.53 ms | 75.5 MiB |
| 1 | Staged | 3.86 ms | 66.54 ms | 6.26 / 15.70 / 29.34 ms | 26 / 30 | 5.45 ms | 74.9 MiB |
| 100 | Immediate | 3.84 ms | 48.33 ms | 16.91 / 63.72 / 120.98 ms | 1 / 1 | 5.12 ms | 69.4 MiB |
| 100 | Staged | 13.66 ms | 11.54 ms | 1.69 / 5.88 / 29.51 ms | 25 / 29 | 3.65 ms | 70.9 MiB |

The single staged cell was first visible on update 26 at the median, or about 0.43 s at 60 Hz.
Its prepared records occupy at most 9,200,000 bytes alongside the registered placements before
publication. The 100-cell run prepares and publishes cells in order and holds at most 92,000
bytes of prepared records at once. Process RSS also includes slot capacities and the allocator.
The soft time limit applies to preparation. The atomic slot publication, first allocation and
host scheduling can still exceed the frame budget. The focused tests cover a reversed handoff,
cancellation, an origin shift and wind changes while a cell is hidden.

A 48-frame software Vulkan replay of the 24-cell forest finished all four views with the
same settled counts as the immediate path (320, 879, 2,831 and 318). No view ended with a
missing cell. One moving panorama frame was still awaiting a cell, and all streamed mesh and
image allocations were released at teardown.

#### Publishing the prepared slots

Four paired runs compared sequential and parallel publication of the same prepared
100,000-placement cell. Each process used three runtime workers with affinity to four logical
CPUs. The two versions alternated order and each yielded 100 warm samples. The parallel copy
uses short disjoint ranges and initializes the large new slot columns as it fills them.

| Publication | Warm p50 | Warm p95 | Warm p99 | Cold range, four samples |
| --- | ---: | ---: | ---: | ---: |
| Sequential | 5.13 ms | 9.92 ms | 39.08 ms | 12.36–30.12 ms |
| Parallel | 3.68 ms | 8.22 ms | 38.99 ms | 10.17–13.49 ms |

The paired runs measure only the final slot copy, including growth. The publication p99
still exceeds 16.67 ms on this host. The stress case verifies the recorded slot order and
handle generations across a mixture of holes and new slots.

#### Uploading the tables after a burst of arrivals

The [draw-table replay](../activation/worldtable.swgs) keeps 100,000 old placements while
bringing in 100,000 replacements in ten updates. The camera and tiny target stay fixed and the
cells are offscreen. Each arrival still populates the instance tables. The last update retires
the old cells. The job time includes CPU mirror updates and device writes, and the Vulkan replay
also records the culling hierarchy job and device memory counters.

```sh
"$compiler" build -f bench/render-benchmark/activation/worldtable.swgs -bc release \
  --out-dir "$bench/activation"
"$bench/activation/worldtable" cpu 10
"$bench/activation/worldtable" vulkan 10 "$bench/activation-shaders"
```

Two paired native Release runs per device reversed the order. The draw table reserves up to
4 MiB of extra capacity and the culling records up to 1 MiB, with up to 25% headroom per growth.
If the device rejects that allocation for budget, it retries at the required size.

| Device | Arrival job p50 before | Arrival job p50 with headroom | Post-change hierarchy p50 | Peak device bytes used before / after |
| --- | ---: | ---: | ---: | ---: |
| CPU | 20.11 ms | 3.98 ms | | |
| Vulkan llvmpipe | 61.87 ms | 50.41 ms | 44.94 ms | 45.1 / 58.7 MiB |

Vulkan's peak reserved memory was 193 MiB in both variants. The used-byte counter includes
live and retiring allocations. The arrival CPU job had large outliers on the cloud host.
The Vulkan hierarchy dominates the remaining time on this replay.

A separate three-pair llvmpipe campaign compared serial and parallel hierarchy ordering after
the capacity change. Splitting the top partitions on the caller and ordering disjoint
subtrees in parallel preserved the leaf membership of the reference sort. The median arrival
hierarchy job fell from 51.04 ms to 30.93 ms and the full draw-table job from 68.26 ms to
44.86 ms. Their parallel p95 values were 95.64 ms and 205.48 ms. Peak reserved device memory
was 193 MiB in both variants.

A subsequent three-pair Release replay moved dense rebuilds to a background worker.
Each table holds at most one snapshot of its culling records. The camera and shadow
passes scan the current slots while the tree is stale. Small changes can refit the
completed tree before publication, and a superseded snapshot is discarded.

| Arrival CPU job (llvmpipe) | Synchronous p50 / p95 | Deferred p50 / p95 |
| --- | ---: | ---: |
| Draw-table upload | 52.90 / 149.36 ms | 13.74 / 103.20 ms |
| Hierarchy step in the upload | 32.37 / 52.53 ms | <0.01 / 4.27 ms |

The rebuilt tree was published 2–4 frames after retirement. Its upload took
0.12–0.48 ms. Peak sampled device bytes in use rose from 58.7 to 85.6 MiB, with
193 MiB reserved in both cases. The arrival p95 remains above the 18 ms budget.
A physical GPU replay is needed to measure the cost of scanning the slots during
the handoff.

Four paired Release runs then isolated the growth of the Vulkan draw buffers.
A growing buffer copies the unchanged prefix on the GPU and stages the changed
suffix. The replay sampled 40 arrivals per variant, including 12 draw-table
growths. The CPU job that writes the draw records on those growth frames took a
median 25.62 ms before and 0.20 ms after the change.

| Arrival (llvmpipe) | Full host copy p50 / p95 | GPU prefix copy p50 / p95 |
| --- | ---: | ---: |
| Draw-table upload | 14.73 / 102.48 ms | 9.07 / 42.57 ms |
| Write draw records | 0.92 / 82.98 ms | 0.26 / 2.63 ms |
| Frame interval | 54.71 / 278.92 ms | 47.58 / 124.95 ms |

Peak sampled device memory in use was 85.6 MiB before and 81.6 MiB after, with
193 MiB reserved in both cases. The remaining peaks include rebuilding the CPU
mirrors and rewriting the culling table when the world change log grows.

A further four-pair replay kept the change log's retained serials when it grew,
so the table could still read its short list of changes. Dense CPU mirrors
reserved capacity on first use and filled new rows directly. The extra initial
CPU capacity is capped at 16 MiB for draw records and 4 MiB for culling records
per table. On the arrival where the log grew, median table time fell from
50.99 ms to 2.29 ms.

| Arrival (llvmpipe) | GPU prefix copy p50 / p95 | Retained log and CPU capacity p50 / p95 |
| --- | ---: | ---: |
| Draw-table upload | 9.39 / 74.82 ms | 4.19 / 20.50 ms |
| Write cull records | 0.08 / 11.89 ms | 0.06 / 0.40 ms |

Both variants peaked at 193 MiB of reserved device memory. The software GPU
instance culling pass still took 25.58 ms at the median in the second variant.
The draw-table job and the GPU pass are timed separately.

The next four-pair replay waited for a quiet update before taking a hierarchy
snapshot after a dense edit to a published tree. Preparing new draw records
also used parallel blocks from 8192 new slots when workers were available.
The first arrival's median upload fell from 16.70 ms to 3.58 ms. Across all
arrivals the paired p50 / p95 changed from 12.50 / 40.90 ms to 5.26 / 20.55 ms.
The tree was published two frames after retirement in each updated run.
Peak sampled device memory stayed at 81.3 MiB used and 193 MiB reserved.

Two additional four-run series used the same updated Release binary on the same
ten-cell burst without the diagnostic clock calls. Across all 120 arrivals,
the draw-table job measured 3.79 ms at p50, 15.14 ms at p95, and 23.80 ms at p99.
Five arrivals exceeded 18 ms, with a maximum of 45.86 ms. The software GPU
instance culling pass measured 22.55 ms at p50 and 55.37 ms at p95.

A separate Linux diagnostic build measured the issuing thread's CPU time.
Four of six draw-table jobs above 18 ms spent at least 18 ms on that thread.
The diagnostic series is reported separately from the Release timings.

The camera and shadow passes now reuse the published tree over an unchanged
prefix of slots while a dense burst adds to the table. They scan the trailing
slots separately, and fall back to a scan of all slots if an edit invalidates
the old prefix. An occlusion pass starts fresh when its node history moves
within the visibility buffer.

Four more paired Release replays compared this behavior with scanning every
slot while the tree was deferred. Each side sampled 40 arrivals on llvmpipe.

| Arrival (llvmpipe) | Full scan p50 / p95 | Tree over the unchanged prefix p50 / p95 |
| --- | ---: | ---: |
| GPU instance culling | 19.50 / 36.75 ms | 10.34 / 21.05 ms |
| Draw-table upload | 2.73 / 8.48 ms | 4.99 / 11.71 ms |
| Frame interval | 35.44 / 123.64 ms | 24.89 / 100.27 ms |

Every draw-table upload after the change stayed under 18 ms, with a maximum
of 15.07 ms. Full hierarchy publication took two or three frames after
retirement in both variants. Peak device memory stayed at 81.3 MiB used and
193 MiB reserved.

## Cumulative check, 15 December 2026

The 320,000-triangle wave mesh took **444 ms for classic levels plus
hierarchy**, down from **30.12 s** with the original mesh algorithms
(67.8 times faster). This is a CPU benchmark on this fixture. The
original edge lookup was especially expensive on its regular grid.

| Median elapsed time | Original algorithms | Updated |
| --- | ---: | ---: |
| Eight classic levels | 664.58 ms | 244.19 ms |
| Hierarchy of 3,375 clusters | 29,453.70 ms | 192.39 ms |
| Both stages together | 30,118.28 ms | 444.21 ms |
| Both stages plus in-memory cluster pack | 30,183.90 ms | 488.88 ms |

The temporary baseline used the simplifier, classic level generation
and hierarchy builder from 7b935fe684 with the current geometry encoder,
layout 2 serializer and pack writer. Tests requiring newer private
helpers were excluded from the historical build and restored for final
validation. The historical and updated runs used the same compiler and
wave input. Three fresh baseline processes ran before 15 updated ones
at e3d35bbd5d. Totals are medians of per-process sums. Including pack
assembly, the ranges were 30.09–30.68 s and 0.44–0.72 s respectively.
The benchmark excludes scene loading, hashing, cache publication and
disk I/O. The pack writer was held fixed, so variation in its timings
does not establish a packing speedup.

All 18 runs produced the same xxHash64 values for the levels
(11569696828371942464), hierarchy (9027648965532861998) and complete
24,490,004-byte cluster pack (9267279334525373291). The older layout 1
hashes below apply only to their original measurements.

### Texture and delivery checks

Nine fresh processes each passed seven texture stress tests. Median
CPU cooking times were 258.23 ms for the 24 BC7 gallery images, 5.78 ms
for six normal maps, 23.46 ms for the BC1 ramp, 2.64 ms for 1,000 small
sRGB images and 108.50 ms for three 4,096-square sRGB images. The last
case varied from 75.77 to 211.28 ms. All eight reported hashes were
stable. The historical texture measurements below were collected
under different host loads.

A separate direct comparison of 41b5ecbc08 with both delivery changes
through e3d35bbd5d measured copying the already cooked bytes. Median mesh
delivery fell from 2.036 to 0.846 ms, fresh RGBA8 delivery from 2.256
to 0.716 ms and cached RGBA8 delivery from 2.158 to 0.714 ms. All 36
ABBA blocks improved. The complete delivered buffers retained hashes
14198615431058608394 (mesh) and 5296840032528719937 (both texture paths).
These timings are outside the mesh cooking totals.

### Final validation

The uninstrumented Linux native Release runs passed **193 tests**,
including 110 focused Prism tests, 56 Assets tests, 18 Pixel block encoder tests,
four Vulkan reflection tests, one shader key stress test and four
shader compiler integration tests. Counts come from individual pass
events. The Prism suite was rerun at d59c805002 to include the additional
HLOD test. Repeated benchmark processes are excluded from this total.
The targeted CPU suites leave full renderer and GPU validation outside this check.

## Meshes

The stress test `renderer.meshcook.swg` builds a 400 by 400 grid of waves with
320,000 triangles. It times the classic level chain and the page hierarchy separately,
including stream preparation in each. Loading and hashing are outside both timers.

| Change | Classic levels | Page hierarchy |
| --- | ---: | ---: |
| Original single run | 618 ms | 29,030 ms |
| 0308d53599, hash both endpoints and reserve the edge table | 810 ms | 1,772 ms |
| 5e50c7ce14, mark common neighbours in wide fans | 619 ms | 370 ms |
| a1a52d779d, stable byte passes on collapse error | 492 ms | 315 ms |
| e0aaa21f17, count border edges using triangle adjacency | 387 ms | 308 ms |

Each optimized row is the median of three runs. The first change only affects the
hierarchy. The classic timings vary with host load. All rows produced eight levels and
3,375 clusters. The descriptor and ordered parts hash to `11569696828371942464` for the
levels and `4591214228383587171` for the hierarchy. The generated mesh uses platform
trigonometry, so compare hashes on the same host and build configuration.

Reserving all candidate, index and error arrays up front was also tested. The
classic median rose to 442 ms and the hierarchy barely changed at 303 ms. This
variant was discarded. The stable sort uses the seam edge buffer as scratch and
can retain one extra 64-bit word per candidate in meshes without seams.

## Packing mesh pages

The same mesh stress test measures writing the in-memory page pack separately,
excluding file I/O. Compressing independent chunks in parallel and borrowing
raw chunks until final assembly brought the five-run median from 169 to 101 ms.
Timing varied widely (98 to 239 ms before, 38 to 116 ms after). Each run
produced 15,388,692 bytes with hash `7563025500078820168`. The Assets tests
write mixed raw and compressed resources twice and read them back.

## Textures

- `938b536007` precomputes the sRGB transfer tables and filters large levels in strips.
  In `renderer.texturecook.swg` the median of three runs fell from 40.35 to 3.29 ms
  for 1,000 images of 32 by 32 pixels and from 216 to 138 ms for three images of
  4,096 by 4,096 pixels. These are uncompressed RGBA8 chains.
- `d04cd0378d` ranks BC7 partitions by distance and skips candidates whose first
  subset already rules them out. In `renderer.bc7cook.swg` the median CPU cook of
  the 24 gallery textures fell from 374 to 358 ms over eleven alternating runs per
  version. All 22 runs produced the same hash, `17845985279778170491`.
- `renderer.normalcook.swg` measures the six gallery normal maps with BC5 XY and
  BC4 Z at every level. A 65,792-byte table of nearest indices and errors reduced
  the median of seven runs from 23.01 to 12.15 ms. The combined hash remained
  `8235600438108238386`. The Pixel test compares all 32,896 table entries
  against the decoder palette, including ties.
- On a fresh seven-run comparison with the same gallery, accumulating BC7
  endpoint fits in four lanes and skipping unchanged quantized endpoints took
  the median from 384.86 to 329.15 ms. The combined BC7 hash stayed unchanged.
- Looking up BC7 endpoint codes at half-integer boundaries then lowered the
  seven-run median to 270.00 ms. A fused multiply-add changed the gallery hash
  in an early experiment. Rounding each squared error before summing restored
  the original bytes. Tests cover every boundary, quarter steps and a rounding tie.
- Keeping raw mip chains in top-first order after a single flip avoids allocating
  and copying a second buffer per subsequent level. Seven-run medians changed
  from 3.70 to 3.38 ms for the small images and 131.82 to 115.68 ms for the
  large ones. The latter is noisy (95 to 246 ms after the change). The streaming
  test compares every level of an odd-sized image to a bottom-first reference
  for both linear and sRGB filtering.

## Shader keys

`3b1420b21f` compacts non-growing fixed-width string replacements in place.
The Vulkan stress test `shader.keys.swg` registers a 4,096-line CRLF shader
16 times. The median of five runs fell from 93.58 to 5.62 ms. The test compares
each key with the LF source. This times registration alone. Shader compilation,
pack reads and graphics pipeline creation are outside the measurement.

## Opaque BC1

- `renderer.bc1cook.swg` times a 2048 × 2048 stepped gray ramp with flat
  blocks and mixed mip levels. Writing equal RGB565 endpoints directly on
  constant RGB blocks reduced median CPU cook time from 61.33 to 38.99 ms
  across six runs per version. The 12 levels retained the baseline hash
  `5269942665984986832`. This workload favors flat colors. Pixel also checks
  the exact endpoint and index bytes when alpha varies.
- Checking BC1 error four pixels at a time reduced the same ramp's median
  from 39.76 to 26.68 ms in a separate comparison (15 warm runs each).
  The mip hash stayed identical. Both implementations passed the same
  odd-size tests for acceptance, a large isolated error in the vector
  or scalar tail, and excessive mean error.

## Planar simplification

- `simplifier.flat.swg` reduces a 400 × 400 grid from 320,000 to 80,000
  triangles. When candidate keys are already sorted, the simplifier skips
  the sort and its scratch buffer. Median reduction time over seven runs
  fell from 125.24 to 110.89 ms. The 240,000 output indices retained hash
  `5197364616499257773`. The curved waves case retained all three hashes.

## Curved mesh sorting

- On the 320,000-triangle waves, counting all four error bytes together
  cut the median time inside the classic simplifier's key sort from 41.97
  to 37.21 ms (six instrumented runs per version, meshes above 50,000
  positions). This measures the sort alone. The topology and pack hashes
  stayed unchanged. The sphere test verifies strict key ordering again
  after the first collapse shortens the candidate list.

## BC1 validation batches

- Scanning 16 alpha bytes per iteration and reducing RGB errors once per
  4,096 pixels lowered the 2048 × 2048 ramp median from 27.77 to 22.58 ms
  over 11 warm runs per version. The 12-level hash stayed unchanged.
  A 17-pixel test moves a single alpha of 254 across every vector lane
  and the tail to check the BC7 fallback.

## Repeated BC7 blocks

- Within a worker's run, identical consecutive RGBA blocks reuse the previous
  16 encoded bytes. The 1024 × 1024 horizontal bands in `renderer.bc7cook.swg`
  fell from 21.568 to 1.715 ms (seven-run medians), retaining mip hash
  `17614948671058219861`. Repetition is high in this synthetic case.
  The 24 gallery images measured 271.14 and 270.05 ms, effectively unchanged,
  with hash `17845985279778170491` in both runs. Pixel checks 130 repeated
  blocks across worker boundaries and an isolated last-byte difference.

## One result per configuration

- The release build fused products and sums of the BC7 fits, and a few near
  ties then chose another encoding than devmode. The encoder now rounds after
  each operation. Both configurations give the ramp hash above, and
  `17753105350495702751` on the 24 gallery images, which took 88.6 ms in
  release against 91.7 ms before (one run each).

## Loading RGBA blocks

- Reading a complete row of four texels with one vector load leaves only
  the partial right edge to clamp per pixel. In a separate nine-run comparison
  the BC1 ramp median fell from 25.510 to 21.439 ms and the repeated BC7 ramp
  from 1.803 to 1.563 ms. The gallery (274.47 to 265.94 ms) and normal maps
  (10.15 to 10.11 ms) varied enough that those gains are inconclusive.
  The hashes matched. Pixel compares widths 5, 6 and 7 to explicitly padded
  images for BC1, BC4, BC5 and BC7.

## Parallel collapse errors

- Above 65,535 candidates the simplifier evaluates independent runs of
  8,192 directed edges, then closes gaps in source order. The key buffer
  now has room for every candidate even when the error limit rejects many.
  On the waves, median key generation for meshes above 50,000 positions
  fell from 43.49 to 21.09 ms. The full classic cook went from 422.55 to
  399.21 ms in the same eight instrumented runs per version. Total times
  varied considerably. All three wave hashes stayed unchanged.
- The stress test filters a sphere using exact constant errors, covering
  empty runs, partial runs and ties. It checks every surviving key against
  the serial candidate order.

## Parallel neighbour lists

- From 65,536 indices, workers collect and deduplicate targets by source
  vertex in the idle edge buffer. The waves' median candidate construction
  time for meshes above 50,000 positions went from 80.80 to 60.61 ms
  (eight instrumented runs per version). The sphere test compares the full
  list to directed edges sorted independently from the original triangles.
  The waves and flat grid retained their reference hashes.

## Spatial ordering

- Morton sorting now shares the simplifier's stable radix passes and uses
  one scale for the entire bounding box. Ordering the initial 320,000 wave
  triangles dropped from 12.59 to 6.51 ms (six-run medians including code
  generation). The sort needs one extra u64 per item for large unsorted
  inputs. A functional test compares repeated codes against a full sort
  across the 1,024-item threshold. The cluster and page pack hashes matched.

## Cluster edge ownership

- Dense levels keep the first four higher-index neighbours per vertex in
  direct storage. Extra edges and sparse levels use the hash table. On the
  waves, counting shared edges across levels fell from 58.16 to 24.68 ms,
  with the full hierarchy build going from 307.54 to 265.05 ms (six-run
  medians). A sphere with five neighbours at its original vertices exercises
  overflow. Adding unused vertices forces the sparse path and the test checks
  the descriptor and every page byte against the dense path.

## Incremental group growth

- Adding only the newest member's edge weights cut group growth from
  1.919 to 0.488 ms across the hierarchy (six-run medians). The reference
  waves still produce 420 groups and 3,375 clusters.

## Combined mesh comparison

- Using the two mesh source files at `c8f2db8c7d` as the baseline with
  the same compiler, dependencies and benchmark, the median sum of classic
  levels, cluster hierarchy and page packing fell from 832.52 to 781.05 ms
  (6.2%). These are eight warm runs per build after one warm-up, without
  profiling instrumentation, scene loading or hashing. All three hashes
  were identical in every run.
- Individual medians were 423.54 to 423.13 ms for classic levels and
  323.90 to 279.02 ms for the hierarchy. Packing, whose code did not
  change, varied widely (43 to 151 ms overall) with medians of 63.52 and
  82.66 ms. The combined median is computed from each run's total.

## Multipart pack assembly

- Reserving storage for all parts before copying reduced the median for
  ten calls to `writeDag` with fresh writers from 137.03 to 109.43 ms
  (six samples per version, excluding compression). A regression test
  checks boundaries and readback after 17 overlapping input slices are
  copied and their backing storage is reused.
- In a final series with all six changes, the same mesh benchmark measured
  739.59 ms total versus the 832.52 ms baseline (11.2% lower). The separate
  warm medians were 391.46 ms for levels, 281.35 ms for hierarchy and
  59.94 ms for packing. Individual stages varied between runs. The difference
  from the previous series cannot be attributed solely to preallocation.
  All nine runs retained the original three hashes, including the 15,388,692-byte pack.

## Four-way BC7 palette search

- For two- and three-bit indices the encoder evaluates four palette colors
  together. Each distance carries its index in the low three bits so equal
  distances still select the first entry. The scalar test covers RGB, RGBA
  and alpha alone, including constant endpoints and subset masks.
- Seven-run medians fell from 286.37 to 274.97 ms on the 24 gallery images
  and from 35.08 to 32.58 ms on a 512 × 512 mixed-alpha noise image.
  Hashes stayed at `17845985279778170491` and `6860012585361413954`
  respectively. The repeated ramp hash also matched.

## Direct mode 6 packing

- Pack the two fixed 64-bit words directly for BC7 mode 6. Pixel verifies
  both parity configurations across the word boundary and the shortened
  anchor index against explicit bytes. All four Prism BC7 hashes matched.
- In nine-run comparisons the final code measured 261.95 versus 267.93 ms
  on the gallery and 23.85 versus 25.55 ms on a smooth 1024 × 1024 gradient
  (hash `9023408317051338840`). The gains are small relative to wall-time
  variation. Separate trials of forced parity lookup, deferred projection
  division and deriving subset means by subtraction did not improve the
  15-run medians and were discarded.

## Cluster publication buffers

- Reserve capacity for the local vertex map and streams before visiting
  indices. The remapped indices fit in a fixed array of 576 entries.
  Publishing the 3,375 wave clusters took 10.18 ms versus 16.00 ms
  (eight-run medians, including bounds and encoding). All mesh hashes matched.
  A full cluster of disjoint triangles checks all 576 local indices, positions
  and colors after reversing the input order through spatial sorting.

## Gathering classic levels

- Keep only source vertex IDs and local indices while remapping coarse
  levels, then copy vertices and extra attributes directly to their final
  aligned ranges. The median sum of the seven coarse-level encodes on the
  waves fell from 15.16 to 8.31 ms (11 runs each, excluding simplification).
  The same approach did not improve cluster publication, which retains its
  existing buffers. A functional test compares the full record against
  manually gathered streams with UVs and colors. All mesh hashes matched.

## Reusing position groups

- Group positions before welding attributes. When every position is unique,
  the original indices already describe the welded mesh. Groups with seams
  compare the source streams via local vertex IDs instead of copying streams.
  On the waves (11 runs), classic levels measured 336.66 versus 376.76 ms
  and hierarchy building 265.38 versus 270.01 ms. Classic timings varied
  substantially, and the smaller hierarchy difference is inconclusive.
- The regression case checks matching and differing UVs on duplicate
  positions, with local and global vertex orders reversed. All three mesh
  fingerprints remained unchanged.

## Paired UV seams

- For a position held by two vertices, compare their attribute bytes
  directly. Allocate a remap only on a match and use the general hash
  path for larger groups. The regression test covers a third vertex
  matching the second, following a weld onto index zero.
- In `renderer.seamcook.swg` a 401-vertex UV split on the 320,000-triangle
  waves took 44.97 versus 56.56 ms to prepare through initial quadrics
  (15-run medians, excluding simplification). The index hash stayed
  `13856913390891824304`. Individual runs were noisy.

## Fused normal planes

- Read each 4 by 4 block once, writing the BC5 red and green plane and
  then the BC4 blue plane into their final ranges in a single allocation.
  This removes the temporary blue image and a second parallel dispatch.
- The six gallery normals with all mip levels took 8.64 ms versus 12.08 ms
  (11-run medians, native Linux Release). All runs produced
  `8235600438108238386`. A 131 by 9 image crosses a worker run boundary
  and tests both partial edges against separate BC5 and BC4 encodes, for
  RGBA8 and converted BGR8 inputs.

## BC4 channel bounds and inner palettes

- Pack the 16 samples for SIMD min and max. Constant channels select index
  zero. Find inner endpoints only when the first fit has an error and the
  block includes 0 or 255. A second 65,792-byte table handles the six inner
  codes. Tests compare every reachable span with the decoder, including ties,
  and cover all constant values and both reserved codes.
- In 21 runs per version, the six gallery normals took 6.53 versus 9.10 ms
  after the fused-plane change. All hashes were `8235600438108238386`.
  An isolated alternating comparison of 65,521 blocks (seven runs per
  version) took 1.70 versus 3.55 ms for constants, 2.84 versus 3.53 ms
  for ramps, 3.10 versus 4.03 ms for steps of 71 modulo 256 and 5.48
  versus 8.91 ms for ramps with one forced 255. All four fingerprints
  matched. Without the inner table the last case was slightly slower.

## Page groups with distinct positions

- If all local vertices are the first source vertex at their position, they
  have distinct positions. Skip the second position hash table in those
  groups. Keep the general weld for any other group. Reserve the local
  arrays from the triangle count and the output indices from each cut.
- The full wave hierarchy took 240.76 versus 244.74 ms (60 runs each in
  one executable, alternating in ABBA order across three invocations).
  The new version won 23 of 30 four-run comparisons by total time. This
  is a small gain. The hierarchy hash remained `4591214228383587171`
  and separate runs also matched the classic and page pack hashes.
- A locked icosphere test compares two successive reductions with the
  general path, checking the exact triangle sequence and reported error.

## Triangle adjacency offsets

- Compute each row's write cursor and the next row's offset in a single
  prefix scan. Fill the rows in index order. A regression test checks
  empty rows, duplicate positions, a rejected triangle and incident order.
- On the waves, building adjacency took 3.50 versus 3.70 ms initially,
  1.72 versus 1.80 ms after one reduction and 0.89 versus 0.93 ms after
  two. These are medians of 20 runs per version per level in ABBA order.
  The new version won 27 of 30 four-run groups. Offsets and triangles
  had identical hashes at every level. Using shifted offsets as cursors
  instead slowed the initial build and was discarded.

## Parallel candidates away from seams

- Once locked vertices are excluded, a position without a wedge only
  needs a comparison against the source vertex. Keep both seam checks
  for paired vertices. The seam stress test now checks exact targets at
  the split and the use of the correct copy by a neighbouring vertex.
- Parallel candidate construction on the waves took 2.19 versus 2.82 ms,
  1.99 versus 2.52 ms and 1.71 versus 1.97 ms on the first three levels
  (20-run medians per version, ABBA order). All 30 four-run comparisons
  favoured the shortcut. Candidate and mesh fingerprints matched.

## Parallel emission of directed edges

- Count candidates within each 1,024-vertex run as workers finish their
  rows. Prefix sums across runs give workers disjoint ranges for emission
  in source order. This costs eight bytes per run. A sphere with 2,048
  unused vertices tests empty runs and the complete remapped edge order.
- On the same three wave levels the parallel candidate stage took 1.91
  versus 2.27 ms, 1.65 versus 1.81 ms and 1.23 versus 1.58 ms. Medians
  cover 20 runs each in ABBA order. 29 of 30 four-run comparisons improved,
  with matching candidate and mesh hashes.

## Triangle orientation checks

- Reject triangles containing the destination from the orientation check
  before loading positions. Use the three corners directly, preserving
  both cross products' order. A concave fan covers flipped and flattened
  triangles at all three rotations of the indices.
- Checking every thirteenth directed candidate on the first three wave
  levels took 13.17 versus 15.31 ms, 6.54 versus 7.61 ms and 3.60 versus
  4.01 ms (12-run medians in ABBA order). These timings isolate the check,
  including candidates the full pass may skip. The decision arrays and
  all three mesh outputs retained their hashes.

## Stable parallel sorting of large mesh key arrays

- From 131,072 keys, count each byte in independent runs of 32,768 keys
  and compute output ranges by byte then run. Each pass preserves the
  input order of equal digits. Extra memory is 2 KiB per run. Smaller
  arrays retain the serial sort. Stress coverage compares to a full sort
  on both sides of the threshold with repeated codes and reused scratch.
- Sorting 955,206, 475,425 and 235,835 wave collapse keys took 3.57, 1.80
  and 1.13 ms versus 6.95, 3.22 and 1.67 ms (12-run medians in ABBA
  order). All 18 four-run comparisons improved. The three sorted-key
  hashes and all three wave cook hashes matched.

## Compact first-position lookup

- Use a half-full or sparser table of one-based vertex IDs. Check the
  original coordinates on collisions. A regression test forces a collision
  with vertex zero and checks two- and three-vertex groups. Signed zeros
  remain distinct for simplification and merge for page ownership.
- On 160,801 wave vertices, grouping for simplification took 5.97 versus
  7.77 ms. The first half and quarter of the vertices took 2.69 versus
  3.14 ms and 1.13 versus 1.47 ms (12-run medians per version). Page
  ownership took 6.25 versus 10.92 ms (20-run medians). All comparisons
  used ABBA order and retained the same representative and mesh hashes.

## Combined wave check through 19d6f8f867

The previous six changes were measured together against the mesh sources
from `d3afb59c42` on native Linux Release. The other sources were held
fixed. The run order was ten updated, 21 baseline, then eleven updated.
Each of the 42 runs executed the 320,000-triangle mesh cook test once.

| Median elapsed time | Baseline | Updated |
| --- | ---: | ---: |
| Eight classic levels | 330.40 ms | 306.69 ms |
| Hierarchy of 3,375 clusters | 244.88 ms | 239.18 ms |
| Both stages together | 575.23 ms | 558.45 ms |
| Page packing | 56.56 ms | 64.91 ms |
| All three stages together | 645.39 ms | 647.57 ms |

Totals are medians of per-run sums. Packing code was unchanged and its
interquartile range was 42.91–93.77 ms before and 49.97–108.87 ms after.
The full timings do not establish a gain including packing. All runs
produced classic hash `11569696828371942464`, hierarchy hash
`4591214228383587171` and pack hash `7563025500078820168`. The final
focused suites passed 53 Prism, 18 Pixel and 51 Assets tests.

## Parallel page copies

- Copy independent page resources in parallel, then register their names
  in input order. A regression test compares the entire pack with serial
  adds across overlapping slices, empty resources, duplicate names and
  reused input storage. Existing callers of the single-resource API keep
  their copy and replacement semantics.
- With the wave hierarchy held fixed, 90 packs per version across three
  ABBA series took 3.92 versus 7.35 ms to add the pages and 32.71 versus
  35.63 ms including finish (medians, native Linux Release). The updated
  path won 42 of 45 four-run comparisons for page copies and 37 of 45 for
  both stages. All 180 packs hashed to `7563025500078820168`. These
  repeated measurements do not predict first-use allocation costs.
- Reusing Zstandard scratch across eight chunks saved less than 1 ms in
  two separate series, with inconsistent wins. That experiment was dropped.

## Parallel payload assembly

- At 32 chunks and above, each worker fills its chunk and the preceding
  alignment gap directly in the reserved file. There is no padding after
  the last chunk. Tests verify the stored payloads, every gap byte and
  file length for 31, 32 and 33 mixed raw and compressed chunks.
- On the wave hierarchy, assembly alone took 1.68 versus 4.46 ms and
  Writer.finish took 26.02 versus 28.89 ms. Full packing took 29.54 versus
  32.39 ms (90-run medians per version, three ABBA series). The updated
  assembly won 44 of 45 four-run comparisons, and full packing won 40.
  Every pack retained hash `7563025500078820168`.

## Large individual resource parts

- Copy single-resource parts of 1 MiB through the u32 allocation limit in
  256 KiB runs. Batch copies retain resource-level parallelism. The test
  compares complete packs at the threshold, including a nonzero starting
  offset, an empty part and a partial final run.
- For the eight classic wave levels, adding the resource took 1.31 versus
  1.77 ms (80-run medians per version over four ABBA series, 39 of 40
  four-run groups faster). With finish included, medians were 21.48 versus
  21.92 ms and just 26 of 40 groups improved. The copy gain is clearer
  than the total. All 160 isolated level packs hashed to
  `17650928870676258203` (producer 42, key 7, resource "mesh", kind 1).

## First pack per process through 63b2c07244

- Compared the pack writer and mesh page code from `994d578b0e` with
  the updated sources, holding all other production sources fixed.
  Each native Linux Release process ran one wave mesh stress test.
  The order was 12 updated, 24 baseline, 12 updated, 24 baseline and
  24 updated. The stress test packs the pages separately from classic
  levels, so it measures the first two packing changes above.
- For 48 processes per version the page pack median fell from 49.21 to
  34.96 ms (29%). The interquartile range narrowed from 43.12–92.60 ms
  to 31.35–39.05 ms. Both 24-run comparisons showed the same direction.
  The unchanged level and hierarchy stages also varied. The combined
  median of the three stages was 589.88 versus 595.03 ms, too close
  relative to the variation to establish an overall speedup.
- All 96 runs retained level hash `11569696828371942464`, hierarchy hash
  `4591214228383587171` and pack hash `7563025500078820168`. The final
  focused run passed 54 Assets and 53 Prism tests.

## Seam edges from incident triangles

- Build adjacency before finding seams. Count neighbours per actual
  attribute vertex using the existing ring buffers, then sort only the
  edges held by one triangle. A grid test splits every interior row and
  checks the ordered endpoints on both sides before reducing again.
- On the waves with a 401-vertex split, seam detection took 0.24, 0.24
  and 0.23 ms versus 1.50, 0.81 and 0.45 ms across three levels (20-run
  medians each, ABBA order). With alternating copies on every strip, the
  same stages took 11.85, 7.51 and 5.27 ms versus 27.19, 14.41 and 7.35
  ms (six-run medians). All seam offset and endpoint hashes matched.
  The ordinary wave mesh, hierarchy and page pack hashes also matched.

## Direct vertex IDs for distinct positions

- Record whether grouping found any coincident positions. For distinct
  positions, specialize the collapse pass to use vertex IDs directly,
  without checking for seams or looking up canonical IDs. A test adds
  an unused coincident pair to force the general path on the same two
  spheres. Serial and parallel reductions must agree on every candidate,
  output triangle and error at two levels.
- Compared against forcing the general path in the same executable, the
  320,000-triangle wave cook took 253.08 versus 291.71 ms for eight classic
  levels and 209.46 versus 221.32 ms for the hierarchy (16-run medians
  per version, ABBA order). The two stages combined took 462.32 versus
  513.03 ms and improved in all eight four-run groups. Both hashes matched
  throughout. The unmodified stress runner also matched the pack hash.

## Preparing triangles with distinct positions

- Specialize the index filter, border counts and quadric accumulation
  using the same position flag as reduction. Reserve the input index
  count before filtering. A tetrahedron test checks invalid, degenerate
  and incomplete triangles and a caller lock in both paths.
- From grouped positions through initial quadrics, the wave mesh took
  20.68 versus 24.21 ms. Keeping all positions but passing only the first
  half and quarter of the triangles took 9.12 versus 10.65 ms and 5.05
  versus 5.90 ms (12-run medians in ABBA order). The triangle, lock and
  quadric fingerprints matched at all three sizes. The standard wave
  test kept its classic, hierarchy and page pack fingerprints.

## Repeated attributes on split vertices

- Compare attributes to the first vertex at a position and walk a bounded
  list of distinct alternatives before using the full hash table. Vertices
  with matching attributes still select the first local index. A regression
  test covers four and ten different UVs at one position, including repeats
  after falling back to the hash table.
- On the two primitives of `rendering/teacup.gltf` (49,944 and 34,608
  vertices), preparation from welding through initial quadrics took 3.31
  versus 4.29 ms and 2.16 versus 2.84 ms. Each comparison used 20 runs
  per version in ABBA order. All four-run groups improved. The triangle
  hashes stayed `15650924357255588425` and `17018155918736357170`.

## Combined mesh check through 4b347a30ed

Compared the four preceding changes against the mesh algorithms at
`16bf3c4c39`, retaining the current file recipe and other sources.
Each Linux Release native process ran one wave cook and one two-primitive
teacup cook. Order was 12 baseline, 24 updated, 12 baseline. The stress
test now compares the teacup's welded indices to the full attribute table
and reports the hash of its encoded classic levels.

| Median across 24 processes per version | Baseline | Updated |
| --- | ---: | ---: |
| Wave classic levels | 299.35 ms | 264.06 ms |
| Wave hierarchy | 237.10 ms | 211.14 ms |
| Wave page packing | 33.72 ms | 33.49 ms |
| Wave total | 572.36 ms | 522.14 ms |
| Teacup classic levels | 10.81 ms | 8.06 ms |

The total is the median of per-run sums, excluding loading and hashing.
All runs retained hashes `11569696828371942464` (levels),
`4591214228383587171` (hierarchy), `7563025500078820168` (pack) and
`6499695460919615240` (teacup levels). The final focused suites passed
72 Prism and 54 Assets tests.

## Parallel Morton code generation

For at least 65,536 items, generate keys in independent runs of 4,096
before the stable sort. On Linux native Release, alternating the old and
new order functions in the same process (24 samples each, ABBA) gave
these medians for the wave mesh and prefixes of its triangle list.

| Triangles | Serial generation and sort | Parallel generation and sort | Key hash (both) |
| ---: | ---: | ---: | ---: |
| 320,000 | 5.988 ms | 2.741 ms | 1935456664651175068 |
| 160,000 | 3.100 ms | 1.621 ms | 7887975456756705705 |
| 80,000 | 1.637 ms | 0.999 ms | 12749906916640845884 |

All 12 paired blocks improved at each size. These timings cover ordering
alone. The focused suite passed 80 tests including a new check of all
65,537 keys across tied centers and a partial run. Wave levels, hierarchy,
page pack and teacup hashes matched the preceding table's reference runs.

## Level-zero clusters

Preallocate the leaves and frontier and fill each Morton run independently.
Reserve the exact number of indices in each leaf. In the native Release
wave benchmark, median leaf construction fell from 4.861 to 1.171 ms
(24 samples per version, all 12 ABBA blocks faster). The hash of frontier
IDs and ordered leaf indices was 5542981185072105376 on both paths in the full-byte recheck.
The focused suite passed 84 tests including HLOD cooking. The wave test
checks 1,666 full leaves and one 128-triangle tail after publication.
The levels, hierarchy, pack and teacup hashes stayed unchanged.

## Cluster adjacency by triangle

Resolve the three canonical endpoints once per triangle and count the
three edges in their original order. On the 320,000-triangle wave,
median partition time fell from 7.092 to 5.598 ms at 1,667 clusters,
6.739 to 5.102 ms at 839 and 5.440 to 4.529 ms at 426. All eight ABBA
blocks improved at each of these sizes (16 samples per version, Linux
native Release). The ordered member hashes matched on all nine frontiers.
The focused suite passed 85 tests with unchanged cooked hashes, including
a dense versus sparse byte comparison with one collapsed edge in each
of the three corner slots.

## Direct edge rows at intermediate density

Keep direct rows up to two original positions per triangle of frontier
capacity. At the 426-cluster wave level, partitioning fell from 4.688 to
3.080 ms (16 native Release samples per variant, eight of eight ABBA
blocks faster). The rows take 4.91 MiB there versus 4 MiB for the
initial sparse table, excluding overflow. The denser levels already
used the same row allocation. All nine partitions retained their hashes.

Upstream introduced layout 2 in the meantime. On this layout the wave
hierarchy hashes to 9027648965532861998 and the 24,490,004-byte pack
to 9267279334525373291 both before and after this change. The 86 focused
tests passed, including comparisons exactly at the row limit and one
position beyond it. Parallel resource naming won only eight of twelve
blocks and was left out.

## Combined cluster build and fingerprint audit

Compared the build, Morton ordering, grouping and group simplification
functions at e37ab4a530 with cdfd6ef7f5 inside one native Release process.
Both used layout 2. Over 32 wave runs each (ABBA), hierarchy construction
including geometry streams fell from 229.47 to 210.90 ms (8.1%, 15 of
16 blocks faster). All 64 hierarchy and pack fingerprints matched the
layout 2 values above. Packing was outside the timed region.

The first temporary probes for integer arrays cast slices to bytes without
scaling their counts, hashing only a prefix. The Morton and leaf values
above have been corrected using explicit byte lengths. A separate run
compared every Morton key at all three sizes and rechecked full leaf
and partition hashes for both builds at all nine levels. The cooked
outputs use byte arrays already and their hashes did not need correction.

## Pack index assembly for layout 2

Compute the final offsets first, then copy each table directly into the
output and fill in the header. For 3,375 wave clusters, median assembly
of the header and index fell from 141 to 46 microseconds, excluding
compression and payload copies (50 samples per version, 25 of 25 ABBA
blocks faster). All 100 index prefixes hashed to 4349281902968805225.
The complete pack retained hash 9267279334525373291.

The 55 Assets tests passed with both writers, and 86 focused Prism tests
passed with the new writer. The new test checks the empty pack and 1,025
descriptors without payloads. It uses the serialized index size because
Index.fileSize() currently returns just the header size for any pack with
no chunks. That separate reader behavior is unchanged.

## Preparing ordered pack resources

Inspect the final section kinds, skip the index sort for ordered batches
and reserve the part, resource and string tables from their actual sizes.
Preparing the layout 2 wave resource tables took 101 versus 163.5 us
before compression (native Release, 50 samples per variant, all 25 ABBA
blocks faster). The combined strings, entries and ranges hash was
7504020348734285581 throughout. The complete pack retained hash
9267279334525373291. All 56 Assets tests passed with both versions,
including replacement across sections and back. The 95 focused Prism
tests passed with the updated writer.

## Parallel targets of a single vertex

Every incident triangle of an unlocked position without wedges has exactly
two other corners. Emit those directly before the per-row sort. Keep the
seam checks for split vertices. Against 3589157813, the first three wave
levels took 1.776 vs 2.283 ms, 1.251 vs 1.492 ms and 1.226 vs 1.682 ms
to collect candidates (native Release, 20 samples per version, 27 of 30
ABBA blocks faster). Full candidate hashes matched at each level
(8029191518115938261, 6719735293850529899, 13959324510461725839).
All 96 focused Prism tests passed, including reversed faces interleaved
with repeated corners. Wave, seam, flat grid and teacup hashes matched.
Two changes to topology marking showed no consistent gain and were discarded.

## First adjacency during face filtering

Count accepted canonical corners while compacting the index buffer and
reuse those counts when filling the first adjacency. The initial wave
preparation after position grouping fell from 20.888 to 19.793 ms.
Using half and a quarter of the triangles with all positions retained
took 8.558 vs 9.259 ms and 4.819 vs 5.271 ms (12 samples per version,
16 of 18 ABBA blocks faster). Complete triangle, lock and quadric hashes
matched. The 97 focused tests passed with unchanged cooked hashes,
including all-rejected input and incident face IDs after compaction.
Direct pair emission on the serial candidate path had inconsistent
timings and was dropped.

## sRGB filter channels

Evaluate the three fixed channel shifts directly. For the nonnegative
transfer table index, add half and truncate to u32. On native Release,
1,000 32-square chains took 3.369 vs 3.808 ms, ten 511-square chains
4.363 vs 5.149 ms and one 4,096-square chain 20.647 vs 22.395 ms
(20 samples each, 29 of 30 ABBA blocks faster). Complete chain hashes
were 5356450669469175072, 14554143054930614241 and 15543533818190774529
on both paths. Unrolling alone had mixed timings. All 98 focused Prism
tests passed, including a scalar rounding comparison for all three
channels across 65,536 input pairs.

## BC1 opacity batches

Use four independent vector accumulators and reduce the alpha mask once
per 256 pixels. A transparent pixel can now cause up to 15 additional
64-byte groups to be read before rejection. Over roughly 16 MiB of
opaque input per timing, medians fell from 372 to 161 us (992 65-square
images), 359 to 210 us (16 511-square images) and 360.5 to 236 us
(one 2,048-square image). All 36 ABBA blocks improved across the three
sizes. These timings cover opacity alone. All 99 focused Prism tests
passed including alpha changes around batch boundaries, a partial batch
and the scalar tail. The BC1 chain hash remained 5269942665984986832.

## Combined layout 2 comparison through 1a196585ac

Compared the simplifier, mesh hierarchy build, pack writer and texture
cook from e37ab4a530 with their versions at 18170bd97a. Both builds used
the current layout 2 serializer, dependencies and stress fixtures.
Four batches of 12 fresh native Release processes ran in updated, baseline,
baseline, updated order. Each process ran five tests.

| Median, 24 processes per version | Baseline | Updated |
| --- | ---: | ---: |
| Wave classic levels | 271.85 ms | 266.87 ms |
| Wave hierarchy | 228.44 ms | 212.59 ms |
| Wave pack | 37.45 ms | 37.21 ms |
| Wave total | 538.44 ms | 522.75 ms |
| Teacup levels | 10.07 ms | 9.60 ms |
| BC1 chain | 22.43 ms | 21.92 ms |

The median of the per-process wave sums fell 2.9%, excluding loading and
hashing. The two baseline batch medians were 533.33 and 543.88 ms,
compared with 530.72 and 513.36 ms after the changes. The hierarchy
accounts for most of the gain. The difference for packing alone is
small relative to run variation. All 48 runs matched on wave levels
(11569696828371942464), hierarchy (9027648965532861998), pack
(9267279334525373291), teacup (6499695460919615240) and BC1
(5269942665984986832). Both sRGB reference hashes passed in every run.
After restoring the uninstrumented sources, the focused suites passed
101 Prism and 56 Assets tests.

## Collapse pairs in processing order

Gather pairs in parallel into the radix scratch when a large reduction
has at least 131,072 eligible keys and requests at least an eighth of
the faces. Short passes retain indirect lookup. If every candidate
qualifies with the same error, consume the original list directly.
The first prototype branched per candidate and slowed the flat grid.
Specializing the loop restored the gain.

On native Release, 20 samples per variant in ABBA order gave the
following medians. Wave selection includes the gather and spans all
eight levels. The flat and sphere measurements time reduction to a
quarter of the source indices after creation.

| Stage | Before | After | Faster blocks |
| --- | ---: | ---: | ---: |
| Wave selection | 118.884 ms | 109.742 ms | 10/10 |
| Wave classic cook | 244.855 ms | 233.654 ms | 10/10 |
| Flat grid reduction | 63.956 ms | 62.179 ms | 9/10 |
| Sphere reduction | 26.209 ms | 25.729 ms | 9/10 |

All 102 focused Prism tests passed. The sphere test checks the ordered
pairs against the original keys. The wave hash stayed 11569696828371942464.
The flat and seam stress tests now hash every byte of the u32 indices,
correcting a prefix-only cast. The full flat grid hash is 6984984519810683798,
the sphere benchmark hash is 5747301538977483349 and the seam input and
prepared triangles agree at 14920622817892713493.

## Local indices for simplification groups

Use one-based 16-bit slots for the group-local vertex map. The group
limit bounds the number of distinct corners at 6,336. Probe collisions
against the original IDs already stored in vertexOf. The table stays
at most half full even with no shared vertices.

Timing all groups serially on each wave frontier, including hashing
the remapped buffers, gave 7.287 vs 9.620 ms at 1,667 clusters,
4.422 vs 5.712 ms at 839 and 2.254 vs 3.419 ms at 426 (16 samples
per version, all 24 ABBA blocks faster). These timings isolate remapping
and do not predict the elapsed gain for parallel simplification.
The remap hashes matched. All 103 focused tests passed, including a
sphere with scattered source IDs compared byte for byte against its
compact version. The layout 2 wave hierarchy and pack hashes matched.

## Bounded cluster publication

Combine a fixed 1,024-slot local table with a bounded list of source IDs
and gather each vertex and its extras directly into the final record.
Unlike gathering alone, this removes the dynamic map as well as both
temporary streams. Publishing all 3,375 wave clusters fell from 11.564
to 8.758 ms (24 native Release samples per version, 12 of 12 ABBA
blocks faster). All 48 hierarchies hashed to 9027648965532861998.
The 105 focused tests passed, including three colliding IDs probing
across the end of the table and then reusing their earlier color slots.
The test uses exact triangle centers so both rotations sort together.

## Combined wave check through a956a6c6ba

Alternated the reduction pass, group remapping and cluster encoder from
3b09d45429 with the updated versions in a single native Release process,
24 runs per version. Median wave cooking time including packing fell
from 478.253 to 474.167 ms (0.9%, nine of twelve ABBA blocks faster).
The hierarchy fell from 192.468 to 187.631 ms. Classic levels measured
246.278 vs 247.451 ms, so the isolated classic improvement did not
repeat in this comparison. Packing took 33.108 vs 33.032 ms. All
48 runs matched on levels, hierarchy and the entire layout 2 pack.

## Large geometry record initialization

For records from 64 KiB through the u32 allocation limit, initialize
only alignment gaps before writing the header and streams. Smaller
records keep the original resize path. Using a reusable output buffer
for the wave mesh, median encoding fell from 802.5 to 373.5 us with
contiguous vertices and from 857.5 to 475.5 us with a reverse map
(32 samples per version, all 32 ABBA blocks faster). Full record hashes
were 143640635113174720 and 6175179644527304781 respectively. This
measures encoding alone, excluding allocation on a cold buffer.
All 106 focused Prism and 56 Assets tests passed. A regression test
checks alignment bytes after reusing nonzero storage, including a
16-byte prefix and an odd vertex count. All cooked hashes matched.

## Reserve complete streaming deliveries

Reserve once for the mesh descriptor, aligned levels and publication
flag. For fresh textures sum the encoded level sizes, and for a valid
cached range use its byte length. Timings cover assembly into an empty
decoder output after cooking or reading, excluding hashing and I/O.

| Native Release median | Before | After | Faster ABBA blocks |
| --- | ---: | ---: | ---: |
| Eight wave levels | 2.260 ms | 1.294 ms | 16/16 |
| Fresh 2,048-square RGBA8 chain | 2.465 ms | 1.247 ms | 10/10 |
| Cached range of the same chain | 2.239 ms | 1.172 ms | 10/10 |

All 64 mesh deliveries hashed to 14198615431058608394 and all 80
texture deliveries to 5296840032528719937. The 108 focused Prism
tests passed, including odd mesh level lengths, reused storage, both
publication flags and complete RGBA8 and BC5 chains from both paths.

## Parallel delivery of large levels

Copy levels from 1 MiB through the u32 allocation limit in independent
256 KiB runs. Against the already reserved delivery path in d422248d4f,
the wave levels took 0.756 vs 1.071 ms, the fresh 2,048-square RGBA8
chain 0.613 vs 1.026 ms and the cached range 0.615 vs 0.980 ms. All
36 ABBA blocks improved with the same two delivery hashes as above.
These are separate comparisons under different host load. The 109
focused Prism tests passed, including a byte comparison one byte below
the threshold, at the threshold and 37 bytes above with a three-byte prefix.

## BC1 error measured during encoding

Accumulate RGB error from the emitted blocks during encoding. Prism
uses the maximum channel error for its preview and also checks the sum
of squared errors for each mip. The cook saves a full RGBA decode and
scan per candidate mip.

On an Intel Core Ultra 9 185H running Windows, native Release cooking of
the 2,048-square stepped ramp fell from a median of 23.732 ms to 8.925 ms
(62.4%). The test times the full in-memory mip chain and excludes image
generation, hashing, and cache I/O. After one warm-up per build, 32 fresh
processes per build ran in ABBA order. All 16 blocks improved. The
ranges were 19.812–38.275 ms before and 6.738–10.268 ms after. All chains
had 12 mips and hash `5269942665984986832`. The ramp favors uniform blocks.

Pixel checks the error totals against decoded bytes across worker runs,
odd dimensions, and converted inputs. Prism checks the full BC1 and BC7
fallback chains byte for byte.

## Classic mesh surface deviation

Run large nearest-surface queries in parallel batches. Inside each query,
visit triangles in source order and use a conservative squared-distance
bound to skip the scaled norm for candidates that cannot win. The retained
distances still use the original norm. Small cuts use the serial scan.

The 320,000-triangle wave case in `renderer.meshcook.swg` uses eight
classic levels. On an Intel Core Ultra 9 185H running Windows, the native
Release median cook fell from 3,308.48 to 601.37 ms (81.8%). A second
series under higher load measured 3,626.84 to 652.83 ms. Each series
used 12 fresh processes per build in ABBA order after warm-up, and all
six blocks in each series improved. Cooking times exclude input
generation, loading, hashing, and I/O.

Repeating only the surface check over the emitted levels took 3,000.48
vs 299.64 ms in the first series. In a separate comparison, a prototype
using Prism's existing BVH builder at every large cut measured 309.85 ms
for that stage including construction, compared with 331.77 ms for the
parallel scan (12 processes per variant). The scan was kept because it
preserves the original triangle evaluation order and avoids relying on
triangle boxes to bound the rounded point calculations.

Run the lathe alone with `--test-tag stress.meshcook.small`. Its serial
cook measured 23.32 vs 23.57 ms over 24 fresh processes per build in
ABBA order. Isolated deviation measured 22.65 vs 22.15 ms. The two
versions' ranges overlap in both measurements.

Wave and lathe fingerprints matched the baseline in every comparison.
The wave descriptor and eight payloads hashed to `1243981309663251492`.
The four lathe levels hashed to `2461469156987347`. The hashes of the
sampled deviations also matched on both cases. Functional tests compare
the direct and parallel distances bit for bit around the parallel size
threshold, including scales that underflow or overflow a squared norm.
All 44 focused Prism tests passed under native Release.

## First draw of a cold paged mesh

The cold cook describes all classic cuts but merges only the coarsest
one before handing the mesh to the renderer. The committed hierarchy
supplies finer cuts on demand. A failed publication or reopen still
produces the complete in-memory chain.

`renderer.pagedmeshfirstdraw.swg` times scene upload through the first
offscreen CPU frame that draws the 80,000-triangle wave mesh, with a
fresh cook cache per process. The timer excludes source generation,
scene import, device creation, and frame readback. On Windows native
Release, the median fell from 391.35 to 355.76 ms (9.1%) over 12 fresh
processes per build in six ABBA blocks after warm-up. Four blocks were
faster. Times varied with host load, from 183 to 3,189 ms before and
182 to 945 ms after. Every first frame drew the same 800-triangle cut
and had pixel hash `2391257663056524673`.

In memory on the same mesh, preparing all cuts took 14.13 ms versus
1.02 ms for the coarsest cut with page validation. Delivery assembly
took 547 vs 2 µs, producing 7,561,601 vs 48,929 bytes including metadata.
These are medians of 12 runs per path in ABBA order within one process,
with hierarchy construction, pack publication, and rendering excluded.

The functional tests compare the initial cut and every later pack cut
byte for byte with the complete in-memory cook. They also check the
complete delivery after publication or reopen fails, including a failed
header read followed by a repaired pack.

## First draw while a cold pack is written

The renderer hands serialized mesh and texture packs to a bounded cache
writer. The first drawable payload can reach the renderer while the write
is in progress. Paged meshes open the pack after a readable local file is
acknowledged. If publication fails, the renderer keeps the base and cooks
the full set of cuts from the source. A full queue skips persistence for
that delivery.

`renderer.cachefirstdraw.swg` adds 250 ms before each local pack write,
leaving source manifests and discovery at their normal speed. It measures
from scene upload to the first 64 by 64 offscreen CPU frame with the paged
wave mesh or the 256 by 256 PNG texture. Source generation, import, renderer
creation, frame readback and pack hashing are outside the timer.

The Windows native Release comparison against `022f85228d` used an Intel
Core Ultra 9 185H. Each series used 12 fresh processes per build in six
ABBA blocks after one warm-up per build. Every process used a fresh cache.

| First draw median | Before | After | Reduction | Faster blocks |
| --- | ---: | ---: | ---: | ---: |
| Paged mesh | 426.55 ms | 159.34 ms | 62.6% | 6/6 |
| Texture | 283.22 ms | 118.11 ms | 58.3% | 6/6 |
| Paged mesh during other builds and tests | 562.14 ms | 283.87 ms | 49.5% | 6/6 |
| Texture during other builds and tests | 295.53 ms | 243.04 ms | 17.8% | 3/6 |

In the first two rows, mesh times ranged from 407.73 to 3,012.44 ms before
and 137.32 to 2,713.06 ms after. Texture times ranged from 276.32 to
2,102.53 ms before and 109.20 to 801.71 ms after. With the new writer,
each asset drew before its pack existed in 11 of the 12 trials in each
series. The reference always drew after publication.

All runs produced the same first-frame hashes (`7476263502628281060`
for the mesh and `4883600675554071261` for the texture) and the same
whole-pack hashes (`14532760987359047524` and `10049998320694070303`,
respectively). The 87 focused Release tests passed. They compare the
cooked texture payloads and mesh cuts byte for byte, and hold pack writes
to verify early delivery, queue saturation and fallback on write failure.
The two focused Vulkan cases passed on both versions, comparing the
cold and cached texture frames for the CPU and Vulkan cooking paths.

## Streamed terrain cooking

Native Linux Release with swc 0.1.1203, a four-core quota and the same pack writer on both
sides of the comparison. The control was `eb32fcd255`. Each cook wrote an aligned region at
(-256,000,000 m, +256,000,000 m), with 32 quads per tile, a one-metre finest spacing and
four paint weights. The cheap sampler used a plane and constant weights. The procedural
sampler and spacing-dependent displacement came from the [alpine flight](../terrain/flight.swg).
Times include writing the pack. The report uses median wall time and maximum process RSS over
three fresh processes at 1,024 m, and one fresh process at 4,096 m.

| Region | Sampler | Wall seconds before → after | Peak RSS MiB before → after |
| --- | --- | ---: | ---: |
| 1,024 m | Plane | 0.69 → 0.44 | 28.0 → 28.2 |
| 1,024 m | Alpine | 11.32 → 6.48 | 28.3 → 28.4 |
| 4,096 m | Plane | 11.97 → 9.62 | 32.3 → 32.5 |
| 4,096 m | Alpine | 177.60 → 92.09 | 31.6 → 32.0 |

| Region | Sampler | Surface and normal reads before → after | Skirt reads before → after |
| --- | --- | ---: | ---: |
| 1,024 m | Plane | 7,432,425 → 3,107,049 | 416,640 → 199,296 |
| 1,024 m | Alpine | 7,432,425 → 3,107,049 | 557,952 → 284,436 |
| 4,096 m | Plane | 118,946,025 → 49,740,009 | 6,908,800 → 3,247,232 |
| 4,096 m | Alpine | 118,946,025 → 49,740,009 | 9,222,272 → 4,658,108 |

The finest cascade uses 1,221 reads per tile, down from 5,445. Coarser surface normal stencils
use 5,445 reads per tile. The surface counts follow from those per-level totals. Subtracting them
from the instrumented sampler totals gives the skirt counts. The alpine displacement ran once per
sample. Scratch space is bounded by three rows of up to 131 samples and one edge's cascade entries.

The complete packs matched byte for byte in all four comparisons. For the 4,096 m alpine pack,
the shared SHA-256 was `b377161598a2328b10e2051fe9be9c6f0d90805ec59b419f52561bd14430c8da`.
The native terrain tests also checked shared normals at signed region coordinates, paint, spacing-
dependent displacement, skirt coverage and geometric error.

## Mounted terrain catalogues

The native Release [catalogue stress case](../../../std/modules/prism/tests/cases/stress/terrain.catalogue.swg)
mounts 32 contiguous 512 m regions at one-metre sampling, moving a one-root window down the
route and back to the first region. It uses the recording device and the default material.

| Mounted regions | GPU primitive records on the CPU | Stream descriptors | Error table bytes | Catalogue bytes counted |
| --- | ---: | ---: | ---: | ---: |
| 1 | 341 | 341 | 4,092 | 339,636 |
| 8 | 2,728 | 2,728 | 32,736 | 2,717,088 |
| 16 | 5,456 | 5,456 | 65,472 | 5,434,176 |
| 32 | 10,912 | 10,912 | 130,944 | 10,868,352 |

The catalogue column counts occupied primitive, descriptor and error records as a lower bound.
The 32 mounts took 16.8 ms in one run after opening their indexes. The first root drew again
on revisit. Resident geometry peaked at 105,792 bytes and fell to zero on `clear`. All 32
catalogues stayed mounted until renderer teardown.

A second run used the same 32 packs for both immediate mounts and mounts interleaved in pairs.
Each interleaved region registered 32 primitives before the other region advanced. The lower
bound includes the mesh mapping needed when the region's IDs are noncontiguous.

| Mount order | Counted catalogue bytes | Mesh mapping bytes | Peak resident geometry bytes |
| --- | ---: | ---: | ---: |
| Contiguous | 10,868,352 | 0 | 105,792 |
| Interleaved | 10,912,000 | 43,648 | 105,792 |

Both routes drew the first root again on revisit. Clearing released all resident geometry
and retained the catalogue. The noncontiguous mapping added one four-byte index per tile.

The slot-reuse route mounts two regions, then opens and replaces the inactive slot while the other
still supplies the current cut. Across two laps of 32 source files it retains 682 primitive and
stream rows and two error tables. The combined lower bound is 684,728 bytes with a 105,792-byte
peak of resident geometry. The sealed route rejects extra mounts, cancels a returning root's
request before reusing its range, and checks the source, elevation and shared material of each
drawn root. The counts exclude files held by cancelled loader requests until retirement.

The three-lap control uses two-quad tiles in five-tile regions and streams one root at a time.
It compares append-only mounts and a sealed two-slot catalogue over 128 and 1,000 unique packs.
The counts stayed the same across all three laps.

| Packs visited | Catalogue policy | Primitive and stream row pairs | Row and error bytes | Retained file descriptors |
| --- | --- | ---: | ---: | ---: |
| 128 | Append | 640 | 673,280 | 640 |
| 128 | Sealed | 10 | 10,520 | 10 |
| 1,000 | Append | 5,000 | 5,260,000 | 5,000 |
| 1,000 | Sealed | 10 | 10,520 | 10 |

The byte counts cover occupied primitive, stream and error records. Every region's IDs were
contiguous and needed zero mapping bytes. Resident geometry was 1,632 bytes at the end of
each lap and zero after clearing. At the lap boundaries every retained descriptor had one
owner and no decode request still owned a file. The control held a reader of the first pack
through publication of its replacement and checked the material and uploaded vertex height
on every visit. The 32-region control also checks cancellation while a frame holds the old slot.

A native Vulkan route on Lavapipe visits six packs twice with two sealed five-tile slots.
The catalog retains ten primitive and stream rows through both laps. After clearing, each of
the ten file descriptors has one owner.
Each active root reads back its expected vertex elevation and draws with its assigned material.
The route peaks at 1,632 bytes of raster geometry, 168 bytes of shared textures and 2,976 bytes
of traced geometry. A held proxy withdrawal keeps the published 25 triangles available and
holds 1,636 device bytes in retirement. The attempted replacement preserves the old slot until
publication completes. Clearing the terrain releases its roots and proxies while the scene keeps
the shared textures.

An overlay holds the device-thread work of the preceding frame for two seconds. The former
replacement call joined that frame and took 2.03 seconds. With the frame check, the same call
returns within 5 microseconds in the measured runs and leaves the frame in flight. The next poll reuses the slot once its
readers retire. [Vulkan terrain catalog regression](../../../std/modules/prism/tests/cases/integration/terrain.catalogue.swg)

## Paint at forced terrain levels

The native Release cook used a flat height field and a two-layer paint weight
`max(1 - abs(x - peak), 0)`. The two stripe peaks were at 16 and 17 m in X. Integrating the
interpolated vertex weight on X in [0, 32] yielded the following widths in metres.

| Grid spacing | Peak at 16 m | Peak at 17 m |
| --- | ---: | ---: |
| 1 m | 1 | 1 |
| 2 m | 2 | 0 |
| 4 m | 4 | 0 |
| 8 m | 8 | 0 |

All cooked elevation errors were zero. On the [alpine flight packs](../terrain/README.md#continuous-flight-with-layered-terrain),
the dominant paint layer changed at 606 of 4,096 positions, or 14.79%, between 1 m and 8 m
uniform cuts. The positions came from Python `Random(91)`, drawing integer X in [0, 1024)
then Z in [0, 2048). The probe decoded the tile for each point and interpolated paint on
its cooked triangle diagonal before shading.
