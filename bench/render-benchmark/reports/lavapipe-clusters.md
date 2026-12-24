# Prism cluster, GPU culling and visibility buffer measurements on Vitrine (lavapipe)

Compiler: `swc-cpp` 0.1.1194, the version of its sources when this report was added. Not measured again with `swc`.

Produced by [`bench/render-benchmark`](../README.md).

These measurements answer the request in backlog std.prism.geometry.001: cut error and page residency
under camera motion on the close chessboard view of Vitrine, and GPU culling and the visibility
buffer on the same scene. Every number below comes from lavapipe (Mesa llvmpipe, LLVM 20.1.2,
256-bit) on a Linux cloud host with 4 cores shared with other work. The load average was 9.6 to
14.0 during the runs. Prefer the counts (triangles, draws, pages, bytes, frames, pixels). The
times only compare modes measured in the same run, and even then they are noisy.

## Method

The historical tagged measurement test loaded the local comparison input
[transparency-vitrine.glb](../../../../filesamples/samples/scene3d/Prism/ComparisonInputs/ImportedScenes/transparency-vitrine.glb). That benchmark-only test and scene are no longer part of Prism tests.
It renders 640x360 frames with one sample, shadows on (one directional sun, four cascades),
screen-space effects and the solar sky off, and validation off. To fit the host memory, every
image is reduced to at most 512 pixels on a side before upload. The full set decodes to about
950 MB and the test process was killed without the reduction. This changes shading cost, not
geometry.

The camera path has 48 frames:

- Frames 0 to 11 approach from the far view (distance 3.8) to the close chessboard view
  (distance 0.35, pitch 35°), with smoothstep easing.
- Frames 12 to 35 orbit 90° at the close distance.
- Frames 36 to 47 pull back to the far view at yaw 28°.

The test compares three cluster states:

- **classic**: the same streamed renderer with `clustersFailed` set on every paged primitive.
  This selects the classic level chain.
- **clusters**: the default cluster path.
- **clusters-cold**: the cluster path with an empty cook directory, timed only from upload to
  the first settled far view.

For each frame the test reads the current frame slot's draw lists:

- It counts camera triangles, cluster draws, instances and shadow triangles.
- It counts resident pages, bytes, pages loaded and evicted, and bytes read from the cook files.
- It measures the worst projected error of what was drawn. For a cluster draw this is
  `MeshClusterDag.projectedError` of its group in the camera view. For a classic draw it is the
  level error times the screen measure of its instance.

The threshold is 1 pixel. Settled views (frames 5, 11, 24 and 35, each pumped until the loader
is idle) must have a cluster error of at most the level error. The jump test renders the far
view, settles it, then cuts directly to the close view and counts frames until the loader is
idle.

The culling part renders the same path on a non-streamed upload (86 instances) four ways:

- `cpu`: GPU culling off.
- `gpu`: `gpuCulling` with `gpuOcclusion` and `gpuShadowCulling`.
- `gpu-frustum`: `gpuCulling` without occlusion.
- `visibility`: `visibilityBuffer` on.

Each run has 3 warm-up frames, then the view state is restarted. The test requires the `gpu` and
`gpu-frustum` images to equal the `cpu` images exactly on every frame. It reports pixel
differences for the visibility buffer. Job times are CPU medians over 48 frames. Pass times are
GPU timestamp medians, which on lavapipe are CPU time too.

## Commands

From the repository root, with a Linux Release compiler built from the measured revision:

```
SWAG_PRISM_VALIDATION=0 python3 tools/tool.py linux-tests std --compiler <release swc> \
    --build-cfg release --module prism --execution native \
    --test-file vitrinemeasure.swg --test-tag integration.renderer.vulkan.vitrine \
    --output-dir <new directory>
```

The linux-tests command selects lavapipe for tags starting with `integration.renderer.vulkan`.
One run takes about 9.5 minutes on this host. The test writes every value as a `measure ...`
line to the test log. The tables below come from two complete runs at commit bd8a177b. Where
the runs differ, the table gives both values or a range.

## Which primitives use clusters

`MeshPageCook` builds a hierarchy for a static primitive of at least 32,768 triangles. Of the 53
streamed primitives in Vitrine, 11 qualify: two champagne bottles and the chess king, queen,
board, pawn bodies and bishops. The castles have 30,528 triangles and stay below the threshold.
The cook directory holds 44 files, 85,226,038 bytes in all. With deferred images, loading took
82 ms.

## Cook time and size

Cook times come from a single thread inside the test. They vary by 10 to 20% between runs and
between identical meshes. The sizes are exact. "L0 ratio" is the level-0 bytes of the hierarchy
over the classic finest level. "Root" is the page that always stays resident.

| Primitive | Triangles | Classic levels | Classic ms | Hierarchy ms | Groups | Clusters | Classic MB | Hierarchy MB | L0 ratio | Root MB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ChampagneBottles 0 | 107,616 | 7 | 256 | 268 | 147 | 1,165 | 8.53 | 12.19 | 1.34 | 0.15 |
| ChampagneBottles 1 | 93,024 | 7 | 199 | 174 | 132 | 991 | 7.43 | 9.37 | 1.25 | 0.13 |
| King (x2) | 40,480 | 5 | 60–73 | 99–114 | 53 | 440 | 4.76 | 6.11 | 1.28 | 0.54 |
| Queen (x2) | 34,368 | 6 | 52–57 | 74–87 | 48 | 381 | 3.41 | 4.66 | 1.36 | 0.20 |
| Chessboard | 92,416 | 3 | 178 | 272 | 91 | 936 | 15.64 | 17.96 | 1.24 | 5.00 |
| Pawn body (x2) | 47,232 | 7 | 86–102 | 87–94 | 64 | 504 | 3.90 | 5.48 | 1.34 | 0.08 |
| Bishop (x2) | 74,768 | 7 | 138 | 115–130 | 100 | 802 | 6.43 | 8.95 | 1.34 | 0.19 |

Over the 11 primitives, the classic chains total 68.6 MB and the hierarchies 89.9 MB.
The cluster hierarchies are 31% larger, and the pack stores both. The hierarchy's level 0 is
24 to 36% larger than the classic finest level, because of per-cluster bounds, cones and
page-local vertex copies. The chessboard is unusual in two ways. Its classic chain stops at 3
levels, and its root page is 5.0 MB. That page stays resident whenever the board is visible.

## Upload and settle

| Run | Upload to settled far view | Frames | Bytes read |
| --- | ---: | ---: | ---: |
| clusters-cold (cook included) | 19.8–21.0 s | 185–196 | 79.7 MB |
| classic, warm cook | 9.5–10.4 s | 7–9 | 25.0 MB |
| clusters, warm cook | 9.5–10.4 s | 7–9 | 25.0 MB |

The renderer holds 900 groups and 7,346 clusters for the 11 hierarchies. The far view draws no
cluster: at that distance every paged primitive takes its classic coarse level.

## Camera path

Selected frames of run 1, classic against clusters. The triangle counts cover camera draws only.
"Read" is bytes read from cook files during that frame. "Pages" is resident groups, and
"Loads/evictions" are group pages in that frame.

| Frame | Distance | Yaw | Classic tris | Cluster tris | Cluster draws | Instances | Classic error px | Cluster error px | Classic read MB | Cluster read MB | Classic resident MB | Cluster resident MB | Pages | Loads/evictions |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 0 | 3.63 | 0 | 193,881 | 193,881 | 0 | 0 | 0.69 | — | 0.00 | 0.00 | 19.2 | 24.2 | 1 | 0/0 |
| 6 | 0.86 | 0 | 237,227 | 237,227 | 0 | 0 | 2.13 | — | 12.85 | 19.71 | 23.1 | 23.1 | 0 | 0/0 |
| 7 | 0.65 | 0 | 358,763 | 330,655 | 171 | 1 | 1.30 | 1.32 | 14.25 | 11.54 | 36.0 | 40.3 | 3 | 3/0 |
| 8 | 0.51 | 0 | 373,563 | 340,662 | 290 | 4 | 504.4 | 81.5 | 6.32 | 19.36 | 38.0 | 47.9 | 44 | 41/0 |
| 9 | 0.42 | 0 | 478,005 | 293,826 | 528 | 5 | 0.95 | 1.25 | 1.89 | 9.31 | 56.5 | 61.5 | 162 | 118/0 |
| 11 | 0.35 | 0 | 532,097 | 291,989 | 582 | 7 | 0.99 | 1.01 | 0.00 | 0.08 | 58.4 | 70.1 | 210 | 15/7 |
| 14 | 0.35 | 3.9 | 538,001 | 292,713 | 618 | 9 | 0.99 | 11.5 | 0.00 | 1.16 | 58.4 | 71.1 | 220 | 2/1 |
| 24 | 0.35 | 50.6 | 528,199 | 274,921 | 454 | 7 | 0.89 | 77.3 | 0.78 | 2.19 | 58.4 | 58.4 | 177 | 2/11 |
| 31 | 0.35 | 83.3 | 499,581 | 287,736 | 607 | 8 | 1.01 | 61.9 | 1.42 | 2.18 | 58.2 | 61.2 | 199 | 28/1 |
| 35 | 0.35 | 90.0 | 517,243 | 264,485 | 451 | 7 | 0.96 | 1.00 | 0.00 | 0.10 | 59.9 | 59.5 | 179 | 0/0 |
| 39 | 0.65 | 73.9 | 389,223 | 340,529 | 76 | 1 | 0.75 | 0.99 | 0.00 | 0.00 | 54.6 | 43.9 | 30 | 1/114 |
| 40 | 0.86 | 66.7 | 356,447 | 305,221 | 0 | 0 | 0.71 | — | 0.00 | 8.21 | 41.6 | 38.8 | 1 | 0/29 |
| 47 | 3.80 | 28.0 | 203,369 | 203,369 | 0 | 0 | 0.62 | — | 0.00 | 0.00 | 19.6 | 19.6 | 0 | 0/0 |

The clusters engage between distances 0.86 and 0.65, on 1 to 9 instances. Path totals over 48 frames, for both runs:

| Path total | Classic | Clusters |
| --- | ---: | ---: |
| Bytes read | 42.8 MB | 121.8–123.9 MB |
| Group pages loaded / evicted | — | 444 / 445 |
| Frames with drawn error above 1.05 px | 4 | 25 |
| Worst drawn error | 504 px (frame 8) | 81.5–103 px |
| Bytes read in the orbit (frames 12–35) | 3.5 MB | 28.9 MB |
| Group loads / evictions in the orbit | — | 191 / 222 |
| Median camera triangles in the orbit | 526,333 | 277,578 |
| Median shadow triangles in the orbit | 943,904 | 770,101 |
| Median recorded draws in the orbit | 265 | about 656 |

## Settled views

Each view is pumped until the loader is idle.

| Frame | Classic tris | Cluster tris | Cluster draws | Pages | Classic shadow tris | Cluster shadow tris | Classic resident MB | Cluster resident MB |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 5 | 248,483 | 248,483 | 0 | 16 | 525,679 | 431,499 | 31.8 | 32.4 |
| 11 (close) | 532,097 | 292,949 | 587 (7 instances) | 212 (27.6 MB) | 1,134,076 | 949,699 | 58.4 | 73.2 |
| 24 | 520,291 | 266,841 | 453 | 178 | — | — | — | — |
| 35 | 509,335 | 254,037 | 453 | 184 | — | — | — | — |

Once settled, the cut is within threshold: the worst cluster error is 0.988 to 0.998 px. At the
close view the cut draws 45% fewer camera triangles than the classic chain at the same error
bound (292,949 against 532,097) and 16% fewer shadow triangles. Even at frame 5, where no
cluster is drawn for the camera, shadow cascades already use clusters (431,499 against 525,679
shadow triangles). Resident memory is 25% higher at the close view, because the root pages and
the refined groups add to the classic coarse levels kept for the shadow and far views.

## Jump from the far view to the close view

| Mode | Frames to idle loader | First-frame drawn error | Bytes read (frame 0 + rest) |
| --- | ---: | --- | ---: |
| Classic | 3 | 4,656 px (coarse board) | 31.3 + 7.3 MB |
| Clusters | 4 | 2.26 px on 147 cluster draws, 23 px on classic draws not yet refined; within 1 px from frame 1 | 23.7 + 28.7 MB |

The cluster path recovers the error much faster, because the root and coarse groups are
already resident and the coarsest cut is already close. It still reads more in total.

## GPU culling (86 instances, not streamed)

The `gpu` and `gpu-frustum` images were identical to `cpu` on all 48 frames, in both runs.

| Mode | Median draws recorded (range) |
| --- | --- |
| cpu | 260 (240–284) |
| gpu-frustum | 335.5 |
| gpu (with occlusion) | 375.5 |
| visibility | 243 |

On 86 instances, GPU culling records more draw commands. Each bucket gets one indirect draw per
pass, and occlusion adds a second phase, whereas CPU culling only records visible draws.
Occlusion drew 42 to 61 instances in the first phase. The second phase added 28 instances over
all 48 frames, at most 4 in one frame, and only during the orbit and pull-back. Vitrine has
little opaque occlusion from these views.

CPU job medians in ms (two runs):

| Job | cpu | gpu |
| --- | --- | --- |
| prepare draws | 0.0131 / 0.0135 | 0.0083 / 0.0087 |
| lights/shadow culling | 0.0040 / 0.0048 | 0.0025 / 0.0026 |
| lights/light upload | 0.0118 / 0.0136 | 0.0029 / 0.0031 |
| draw slots | 0.0031 / 0.0033 | 0.0164 / 0.0164 |
| cull | 0.003 | 0.003 |
| record | 0.22 | 0.24–0.25 |

The CPU side saves only microseconds at this instance count. The "draw slots" job pays for
writing the GPU cull input.

GPU pass medians in ms (lavapipe):

| Pass | Time |
| --- | --- |
| instance culling | 0.19–1.1 (gpu-frustum 0.23–3.3) |
| shadow culling | 0.13–0.20 |
| occlusion depth pyramid (3 a frame) | 0.14–0.83 |
| instance occlusion | 0.08 |
| depth prepass, second phase | 0.22 |
| depth prepass | about 180–190 in all modes |
| forward | 363–385 |
| shadow (per cascade) | 284–316 |

The culling passes are below 1% of a lavapipe frame. Shading dominates.

GPU culling cannot run on the cluster path today. `Renderer.cullFilter` disables it whenever
images or meshes stream, so this part had to use a plain upload. With GPU culling on, the frame
triangle statistics count only CPU draws.

## Visibility buffer

Run on the same plain upload and path, against the `cpu` forward run:

| Pass | Forward | Visibility buffer |
| --- | ---: | ---: |
| depth prepass / visibility pass | 180–189 ms | 237–340 ms |
| depth copy | — | 3.0–3.3 ms |
| forward (opaque) | 363–365 ms | 75–108 ms |
| shadow (per cascade) | 284–316 ms | 183–248 ms |

The visibility pass costs more than the depth prepass on lavapipe. The opaque forward pass then
falls by a factor of 3.4 to 4.8, so the opaque total drops from about 545 ms to about 320 to
450 ms. The shadow passes record the same work in both modes, so their difference is load noise.

Image difference against forward per frame, 230,400 pixels:

| Statistic | Median frame | Worst frame |
| --- | ---: | ---: |
| Differing pixels | 87,804 | 107,428 |
| Pixels beyond 8 codes | — | 994 |
| Largest channel difference | — | 197 codes |
| Mean absolute difference per channel | 0.36 codes | 0.48 codes |

Most differing pixels are off by a code or two. This is consistent with the gradient
difference (analytic against quad derivatives) found on the smaller fixtures in std.prism.materials.003.
The test does not locate the large differences in the image.

## After per-cluster residency (8ea6f5cc)

While this report was written, origin/master moved to 8ea6f5cc. Residency there is per cluster
rather than per group: a resident cluster that no view needs stays resident for 120 plans
(`MeshStreaming.RetainedPlans`) unless the memory budget needs its bytes. The test was adapted
(its residency counts now count clusters, not group pages) and run once more on the merged tree
(load average 8.0 to 12.3, same compiler binary as above). The classic, culling and visibility
buffer results did not change: identical counts, and the visibility buffer still differs in a
median of 87,819 pixels per frame. The cluster path changed:

| Path total | Classic | Clusters at bd8a177b | Clusters at 8ea6f5cc |
| --- | ---: | ---: | ---: |
| Bytes read over 48 frames | 42.8 MB | 121.8–123.9 MB | 74.3 MB |
| Bytes read in the orbit (frames 12–35) | 3.5 MB | 28.9 MB | 13.4 MB |
| Loads / evictions | — | 444 / 445 groups | 1,561 / 0 clusters |
| Frames with drawn error above 1.05 px | 4 | 25 | 32 |
| Worst drawn error | 504 px | 81.5–103 px | 197 px |
| Median camera triangles in the orbit | 526,333 | 277,578 | 262,671 |
| Median recorded draws in the orbit | 265 | about 656 | 627.5 |
| Most resident geometry | 59.9 MB | 71.7 MB | 61.6 MB |

Retention removes the evictions and cuts reads by 40% (by 54% in the orbit). The settled views
are unchanged: 292,949 triangles and 0.998 px at the close view, 254,037 to 266,841 triangles
in the orbit. The motion error got worse. From frame 9 to frame 32 the cut draws coarse
clusters with 11 to 197 px of projected error in all but 1 frame. This includes frames
where little arrives: frame 19 reads nothing and loads 6 clusters, yet draws a 106 px error.
Clusters arrive at 0 to 86 a frame during the orbit, 1,682 resident at its end. At group
granularity, 118 groups (about 950 clusters) arrived in one frame. The test does not show
whether the limit is the loader's request count, the cluster budget of the plan, or the order
of the requests. A jump after the path starts with most clusters retained: it reads
5.2 + 20.7 MB and the cluster draws are within 1 px from the first frame (classic draws not
yet refined still show 4.4 px). Because of retention, this jump is not comparable with the one
measured at bd8a177b.

## After demand of every child of a refined group

Instrumenting the orbit at 8ea6f5cc showed that the loader was not the limit: almost every
missing cluster the frame demanded was already requested, and was ready in the loader by the end
of the frame. Two rules of `MeshClusterDag.demand` caused the error. First, it listed only the
children in view of a refined group. The resident cut keeps a group refined only while each of
its children in view is resident, so a child the orbit brought into view before it loaded sent
the whole region below that group back to its coarser products (one missing child of a group
just below the root drew 96 px). Second, it listed the children of a group the resident cut did
not refine yet only below groups it did refine, so a region newly in view refined one level per
round trip (all 8 children of a group missing, 84 to 171 px).

Demand now lists every child of each group the wanted cut refines, in view or not, and the
children of every group the wanted cut refines and the resident one does not, at all depths at
once. The GPU demand in `clustercut.comp` follows the same rule. Growing each cluster's box by
half its size on each side instead of the first rule left 28 frames above 1.05 px (worst
122 px) on the orbit alone; the second rule alone left 27 (worst 111 px). One run on the merged
tree (same compiler binary):

| Path total | Clusters at 8ea6f5cc | Clusters, every child demanded |
| --- | ---: | ---: |
| Bytes read over 48 frames | 74.3 MB | 80.3 MB |
| Bytes read in the orbit (frames 12–35) | 13.4 MB | 14.9 MB |
| Loads / evictions | 1,561 / 0 clusters | 2,551 / 0 clusters |
| Frames with drawn error above 1.05 px | 32 | 15 |
| Worst drawn error | 197 px | 9.0 px (frame 29) |
| Median camera triangles in the orbit | 262,671 | 277,046 |
| Median recorded draws in the orbit | 627.5 | 603 |
| Most resident geometry | 61.6 MB | 74.4 MB |

Ten of the 15 frames are cluster frames above 1.05 px, the worst 9.0 px; the others are classic
draws not yet refined. The settled views are unchanged (292,949 triangles and 0.998 px at the
close view), with 83.2 MB resident at the close view: the children out of view of refined
groups stay resident. The jump after the path reads 5.2 + 20.7 MB and is within 1 px from its
first frame, as at 8ea6f5cc. In the functional test of the waves, a cold close view now reads
the 829,304 bytes of the pages of its refined groups (104,408 bytes before) and keeps 454,136.

## On master a19c5b2c, and with the cut on the GPU

Master a19c5b2c adds the GPU cluster cut for shadow views, per-cluster two-phase occlusion and
compute rasterization of the GPU buckets, all off in this test's settings. Run once as is, the
CPU cluster path of the 48-frame path reads 89.1 MB (14.9 MB in the orbit), loads 2,551
clusters with no eviction and holds at most 74.4 MB of geometry. 16 frames exceed 1.05 px: 11
with cluster draws above it (worst 9.0 px, frame 29) and 7 with classic draws above it (worst
3.8 px). Four classic frames are on the approach (frames 3 and 6 to 8, at most 2.1 px), as on
the classic path. The three others are on the pull-back (frames 38 to 40, up to 3.8 px): the
chessboard returns to its classic chain at its coarsest level, level 2 of 3, because its finer
classic levels were released while clusters drew it. Settled views and the jump are unchanged.

Keeping the clusters drawn while the classic level within the error is not resident was tried
once and reverted: frames 39 and 40 then drew 25.1 and 22.4 px of cluster error, and frame 6
23.8 px.

The test now has a fourth run, `clusters-gpu`, with `gpuCulling` and `gpuShadowCulling`: the
camera's and the shadows' clusters are cut on the GPU and the plan streams what the GPU's cut
reads back. GPU culling now runs with streamed meshes. The test sees only the draws the CPU
records, so the clusters the GPU draws count neither in its triangles nor in its cluster error;
classic draws are still measured.

| Path total | CPU cut | GPU cut |
| --- | ---: | ---: |
| Bytes read over 48 frames | 89.1 MB | 103.8 MB |
| Bytes read in the orbit (frames 12–35) | 14.9 MB | 43.4 MB |
| Loads / evictions | 2,551 / 0 clusters | 3,427 / 0 clusters |
| Most resident geometry | 74.4 MB | 79.7 MB |
| Frames with classic draws above 1.05 px | 7 | 12 |
| Worst classic draw | 3.8 px | 504 px (frame 8) |
| Median recorded draws in the orbit | 603 | 508 |

The GPU run's classic frames above 1.05 px are frames 3 and 6 to 8 of the approach, where the
chessboard draws its classic chain as on the classic path (504 px at frame 8), and eight orbit
frames (12 to 14, 25, 26, 34 to 36) at 16.8 to 41.0 px, each an instance drawn at level 6 of 7,
its coarsest, with nothing finer resident. Its jump to the close view draws the coarse board for
3 frames (4,656 px) before it settles in 4 frames; the CPU path's jump is within 1 px of cluster
error from its first frame (4.4 px on classic draws). Why those classic levels are missing was
not established: the CPU skips the measure of a draw the last GPU cut asked clusters for, and
the GPU's choice between clusters and the classic level reaches the CPU a few frames late.

On 767e5276, `measureMeshDemand` was changed for one run to ask for the classic level of every
undeformed draw the GPU cut did not ask clusters for, as well as measuring its clusters. The GPU
run then had classic draws above 1.05 px in 11 frames against 12. The jump drew the coarse board
for 2 frames instead of 3. The orbit frames were unchanged: frames 12 to 14, 25, 26, 33 and 34
still drew an instance at level 6 of 7 with nothing finer resident (17.4 to 41.0 px), the same
primitives as before. The run read 115.8 MB against 103.8 MB, and 45.6 MB in the orbit. So the
missing classic demand is not what leaves those instances at their coarsest level, and the
change was not kept. In the same run the CPU cut drew 103.2 px of cluster error at frame 8,
where the earlier run drew 1.7 px, with nothing in that path changed: the CPU path's frame
errors vary from run to run.

Printing, for each classic draw above 1.05 px of the GPU run, the state the renderer held showed
the cause. In the orbit frames, the root of the instance's hierarchy was resident in the GPU
tables and on the CPU, and the streaming occlusion did not hide the instance's box. The GPU had
chosen the classic level (its gate said classic), and rightly: the wanted cut of each instance
drew 32,400 to 36,000 indices against a limit of 5,904 to 23,616. But the classic levels of
those primitives were not resident (level 6 of 7, the coarsest), and the demand of the frame
that switched held no scale for them. While the GPU drew clusters, the CPU skipped the measure
of those draws, so their classic levels were never asked for and were released; the switch then
waited for them for 2 frames (frames 12 and 13 for 6 instances of primitive 16, 24 and 25 for 7
instances of primitive 14, 32 and 33 for one of primitive 22).

The draws the GPU cut asks clusters for now still ask for their classic level within the error.
One run on 9ab6d9ba merged with origin/master:

| Path total, `clusters-gpu` | Before | Classic level kept |
| --- | ---: | ---: |
| Frames with classic draws above 1.05 px | 12 | 4 |
| Worst classic draw in the orbit | 41.0 px | 0.97 px or less |
| Bytes read over 48 frames | 103.8 MB | 97.0 MB |
| Bytes read in the orbit (frames 12–35) | 43.4 MB | 28.7 MB |
| Most resident geometry | 79.7 MB | 101.7 MB |

The 4 frames left are those of the approach (3 and 6 to 8, 504 px at frame 8), as on the classic
path. The jump to the close view still draws the coarse board for 3 frames (4,656 px) and now
settles in 6 frames against 4. The CPU path of the same run is unchanged: 15 frames above
1.05 px, worst 9.0 px.

The same demand was tried once on the CPU cluster path, on 0523b0cf: every draw of a dense
primitive asked for its classic level within the error, whether its cut drew clusters or not.
The pull-back frames 38 to 40 no longer drew classic levels above 1.05 px: the CPU path's classic
frames above it fell from 7 to 4, those of the approach. Its frames above 1.05 px fell from 15 to
14, but frame 29 drew 68.8 px of cluster error against 9.0 px, a frame where a new instance
arrives and whose error already varied between runs on this path. The path read 86.2 MB against
89.2 MB (19.8 against 15.0 MB in the orbit), and the most resident geometry rose from 74.4 to
95.2 MB, 94.1 MB at the settled close view against 83.3 MB. In the functional test of the waves,
the close view then also reads the classic finest level and exceeds its 829,304-byte bound. The
change was not kept: it holds a classic level and the clusters that replace it at once.

## Findings

- The cut does what it is meant to do once settled. At the close chessboard view it draws 45%
  fewer camera triangles than the classic chain at a 1 px bound, and the worst settled cluster
  error is below 1 px.
- At bd8a177b, page churn without memory pressure dominated under motion. `pumpMeshPages`
  dropped a group as soon as no view wanted it, with no recency. With 60 to 73 MB resident
  against a 512 MB budget, the orbit evicted 222 groups, reloaded 191, and read 8 times what
  the classic chain read. Per-cluster residency with retention (8ea6f5cc) removes the
  evictions and cuts the path's reads from 124 to 74 MB.
- At bd8a177b, the drawn error during motion rose to 11 to 103 px in 25 of 48 frames: the
  frame draws the resident parents while the children load. The classic path is within 1 px in
  all but 4 frames, but its worst frame (504 px) is worse.
- With per-cluster residency the motion error was worse: 32 of 48 frames above 1.05 px, up to
  197 px. The cause was the demand, not the arrival rate: a refined group missing one child in
  view drops its whole region, and a region newly in view refined one level per round trip.
  Demanding every child of a refined group, at all depths at once, brings it to 15 frames and
  9.0 px, for 8% more bytes read and 21% more resident geometry at the peak. On a19c5b2c the
  classic draws that remain above 1.05 px on the pull-back come from classic levels released
  while clusters drew the chessboard.
- With the cut on the GPU, streaming works on Vitrine but reads 2.9 times as much in the orbit
  as the CPU cut, and draws instances at their coarsest classic level in 8 orbit frames (up to
  41 px) and the coarse board for 3 frames of the jump.
- Clusters raise recorded draws about 2.5 times (about 656 against 265 in the orbit), one draw
  per cluster run. This is the case for the multi-draw and GPU cut work in std.prism.geometry.001.
- The chessboard's root page is 5.0 MB, and its classic chain has only 3 levels. A large flat
  mesh simplifies poorly under the current error bound.
- GPU culling and occlusion are exact but do not pay off at 86 instances. Occlusion culls almost
  nothing on Vitrine. At bd8a177b they did not combine with mesh streaming; on a19c5b2c the GPU
  cut streams clusters (section above).
- No renderer defect was found. The renderer source is unchanged.

## Not done

- Sponza was not measured.
- No GPU other than lavapipe was available, so every time above is a CPU rasterizer time
  under load.
