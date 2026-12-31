# Beech fern cluster transitions

Swag Scope Release on Windows Vulkan, using the Electric Dreams Megascans
`SM_BeechFern_05.uasset` and a fresh cook directory for each variant. The
source contains 670,338 triangles. Counts below are G-buffer input primitives,
including triangles that never cover a pixel.

## One plant

Use the orbit target (-0.01886, 0.08927, -0.00074), yaw 30 degrees and pitch
44 degrees. Output was 2769 by 1470, internal raster 1976 by 1049.
Sample after 1.75 seconds at each distance and then return to the start.

| Distance (m) | Original | Area redistribution with loss check |
|---:|---:|---:|
| 0.68 | 584736 | 385469 |
| 1.5 | 255737 | 127795 |
| 3 | 90638 | 56449 |
| 6 | 27400 | 15456 |
| 12 | 14028 | 5446 |
| 24 | 9862 | 5489 |
| 48 | 8145 | 7025 |

The return to 0.68 m produced 385469 triangles again. Investigate the
increase from 12 to 48 m with per-cluster visibility and occlusion data.

Summing unsigned triangle area over each complete cook frontier gives
0.13952 square metres for the source, 0.00588 for the original root and
0.13418 for the revised root. The revised 8049-triangle frontier still
drops to 0.10200. This diagnostic ignores overlap, alpha and projection.
An earlier experiment reached 1699 root triangles but dipped to 0.04748
square metres at 3261 triangles. Limiting displacement to sample spacing
alone stranded 77675 triangles at the root and retained only 0.07839.

## Repeated placements

The temporary test fixture called `Prism.Scatter.place` with a flat 12 by 8 m
rectangle centred at the origin, density 8, seed 782, scale 0.8 to 1.2 and
one prototype. The 768 placements shared one cooked mesh. The receiver
was excluded from rendering. Use target (0, 0.1, 0), yaw 0 and pitch 44.
For i from 1 through 160 set distance in metres to
`11 * (1/11) ^ (sin(pi * i / 160) ^ 2)`. Wait 36 ms before querying frame
statistics at each position. The application also draws between queries.

With the earlier 1699-triangle variant at 1423 by 755, bounding traversal
by the largest adaptive error in each subtree reduced visits from 527110
to 8635 and median GPU cut time from 6.39 to 0.89 ms at 11 m.
This comparison isolates traversal. It does not measure the final cook.

Before the camera changes, feedback counted 128 camera fallbacks during
the trip and 82 in the next 100 frames. With the revised cook and camera
changes, two trips recorded zero camera fallbacks over 236 and 241 frames
and the 100 frames after each. Peak relative changes between sampled
primitive counts fell from 525% to 15% and 16%. Dynamic resolution was
active, so the trips compare the combined changes. Median GPU cut times
were 1.66 and 1.70 ms during motion, with 95th percentiles of 3.61 and
3.11 ms. Frame times still exceeded 100 ms. Measure shadow overflows,
resolution changes and projected leaf silhouettes separately before
claiming stable visual transitions.

## Silhouette review, cluster layout 11

The previous cook could recover total area by enlarging a few disconnected
pieces. At 4 m and 3 m this produced large triangles across the gaps between
fronds. Disabling expansion in a control cook removed the spikes but left
sparse fragments at 6 m. The revised cook prices oriented area change in
boundary collapses, widens free rim vertices and estimates spacing on the
replacement triangles. An isolated tip also pays for its span.

Recook each variant. With the 768 placements above, capture the same centre
region at 6, 4, 3, 2, 1.5, 1, 1.5, 2, 3, 4, 6 and 11 m, then capture during a
continuous pass from 4.5 to 2.5 m and back. The conspicuous triangular spikes
disappeared from the inspected crops. Fronds still thin out with distance
and fine edges break up during motion. The revised root costs 8397 triangles
and measures 0.10560 square metres. This is less geometric area than layout
10 despite visibly better frond outlines.

As a diagnostic, repeat with the internal grid held at 1147 by 609. At 4 m
the approach and return measured 7.366 and 7.365 million G-buffer input
primitives. The crops still differed. Matching counts do not prove an
identical cut. Compare cluster IDs, alpha coverage before reconstruction
and temporal history at the same camera pose in std.prism.geometry.112.

## Resampled leaves, cluster layout 12

Collapsing edges erased thin leaflets, and clusters that share no edge were never grouped, so
the root stalled. Layout 12 replaces compact sets of leaf triangles by rectangles of the same
visible area, centroid, orientation and spread, and groups separate clusters by position.

These figures come from a CPU rasterizer, not from the renderer. It draws the full mesh and the
adaptive cut at a 1 px target with 16 samples per pixel, a focal length of 1000 px and a 1024 by
768 view, without the alpha mask except for the fern. Holes and spill are the coverage lost and
added, as a share of the coverage of the full mesh.

### The fern

The orbit is the one above.

| Distance (m) | Layout 11 holes / spill | Triangles | Layout 12 holes / spill | Triangles |
|---:|---:|---:|---:|---:|
| 0.68 | 0.6% / 1.2% | 341k | 2% / 0.6% | 342k |
| 1.5 | 10.5% / 6% | 116k | 9.7% / 4.2% | 81k |
| 3 | 33% / 10.4% | 39.8k | 12.4% / 7.7% | 20.9k |
| 4.5 | 47.8% / 13.4% | 22.9k | 12.7% / 9.4% | 10.2k |
| 6 | 55.3% / 12.9% | 20.2k | 13.8% / 11.4% | 5.2k |
| 12 | 72.8% / 18.9% | 8.5k | 14.8% / 14.1% | 1.3k |
| 24 | 72.6% / 16.4% | 8.4k | 13.6% / 15% | 0.3k |

Close up, layout 12 loses slightly more than layout 11. The root fell from 8397 to 160 triangles.

To isolate level switches, draw from one camera the cut of that place and the cut of a place 2%
farther, and compare coverage over blocks of 4 by 4 pixels. From 14 to 1.2 m in 122 steps, the
largest change fell from 82% to 7.8% of the covered area, and the sum of all changes from 386% to
58%. Temporal reconstruction is not part of this measure.

### Other meshes of the scene

The camera looks at the centre of the bounds, yaw 30 and pitch 25 degrees, from 6 and 54 times
their radius. Times are one run each on 20 threads and vary by about 15%. Peak is the memory the
cook adds to its input, sampled every 2 ms.

| Mesh | Triangles | Cook (ms) 11 / 12 | Peak (MB) 11 / 12 | Root 11 / 12 |
|---|---:|---:|---:|---:|
| QuarryCliff 01 | 7.42M | 5866 / 2694 | 591 / 416 | 1495 / 112 |
| CliffVine 04 | 5.54M | 6094 / 2440 | 449 / 298 | 191 / 166 |
| IvyForTrees 01 | 4.89M | 6232 / 2200 | 680 / 626 | 53789 / 146 |
| BirchTreeStump 01 | 4.00M | 3340 / 1606 | 206 / 235 | 797 / 122 |
| MossyTree 01 | 2.50M | 1930 / 907 | 200 / 181 | 1868 / 150 |
| EuropeanHornbeam 02, twigs | 2.04M | 1610 / 952 | 138 / 210 | 1804 / 122 |
| Elderberry 09 | 0.94M | 1362 / 775 | 122 / 68 | 18 / 114 |
| CloverVarieties 05 | 0.32M | 327 / 269 | 178 / 59 | 280 / 154 |

| Mesh | 6 radii, holes / spill 11 | 12 | 54 radii, holes / spill 11 | 12 |
|---|---:|---:|---:|---:|
| QuarryCliff 01 | 1.9% / 0% | 1% / 0.2% | 6.1% / 3.3% | 3.2% / 1.6% |
| CliffVine 04 | 53.7% / 24.8% | 11.9% / 48.5% | 24.5% / 81.6% | 23.6% / 44.6% |
| IvyForTrees 01 | 46.6% / 8.6% | 8.2% / 30.5% | 96.6% / 0% | 15% / 43.8% |
| BirchTreeStump 01 | 1.1% / 0.9% | 3.9% / 0.6% | 10.2% / 5.2% | 3.4% / 2.3% |
| MossyTree 01 | 3.4% / 0.9% | 3.1% / 0.6% | 9.5% / 4.4% | 5.2% / 4.8% |
| EuropeanHornbeam 02, twigs | 24.7% / 23.3% | 9.4% / 35.6% | 97.6% / 0% | 13.9% / 53.8% |
| EuropeanHornbeam 02, leaves | 5.6% / 5.1% | 6.7% / 6% | 19.3% / 8.7% | 10.4% / 14.2% |
| Elderberry 09 | 2.3% / 5.3% | 7.3% / 5.2% | 13.4% / 15% | 16.1% / 8.5% |
| CloverVarieties 05 | 20.6% / 25.4% | 17.8% / 18% | 21% / 47.4% | 9.8% / 39.6% |

Much of the time saved comes from the grouping of clusters: these files number their vertices in
no spatial order, so the ranges that split this work between jobs were given up. Numbering
positions by first use took the grouping of the cliff from 2480 to 630 ms with the same result.

Tubes stay too wide: ivy, vines and twigs spill 30 to 55% at the distances above. A flat rectangle
does not look like a tube from every side, and layout 11 lost most of these meshes instead.

In Swag Scope on Windows Vulkan, fern fronds that were broken up at 3 m, 6 m and during a dolly
from 4.5 to 2.6 m stayed whole with an early build of layout 12. Only one plant was reviewed, not
the repeated placements.

## A forest of these meshes

A temporary fixture replaced the scene of the fern in Swag Scope with 1.75 billion triangles of the
meshes above on an 80 m square: ferns, hornbeams, elderberries, clover, vines, ivy, mossy trees,
stumps and cliffs. The host has 13.7 GB of memory, about 5 GB of it free, and an integrated Iris Xe
GPU that shares it. Output was 1863 by 911; dynamic resolution stayed at its floor of 932 by 456.
GPU times are the sum of the passes, one run each. Runs of one build differ by up to 30%.

| | Layout 12 alone | With the changes below |
|---|---:|---:|
| Meshes refused by the cook memory budget | 4 | 0 |
| Plans without room for clusters while the forest is in view | yes | none seen |
| Orbit at 25 m, GPU median / p95 (ms) | 99 / 220 | 37 / 103 |
| Dolly from 60 to 3 m, GPU median / p95 (ms) | 36 / 108 | 33 / 69 |
| Still from 60 m, GPU median (ms) | 24 | 36 |

- The cook estimates follow what each phase holds. A cook that runs alone may use most of the free
  memory, and the others wait for it instead of falling back to a coarse mesh. The 7.4 million
  triangle cliff had reserved 3.8 GB for a peak of 1.5 GB.
- A read larger than the whole staging budget now runs by itself. The 270 MB stump waited forever.
- A view that moves can go a few plans without feedback of its draws. Such a plan left the clusters
  no room, the pool dropped every page, roots included, and the forest drew its classic levels:
  the G-buffer rose from 6 to 45 to 62 ms. The clusters keep their share as long as a hierarchy exists.
- A plan drops the pages of the previous view as the new ones need their room. Dropping them first
  emptied the pool, or blocked every load for hundreds of frames when paced.

The virtual shadow rows (9 to 15 ms) and the forward pass (8 to 11 ms) then led the frame.

### Shadows that ask for more than the pool holds

Same fixture and host, commit 1a08c862a6 against the same tree with the changes below. The camera rests 45 s,
walks 50 m in 5 s, then rests 12 s. Means of about 40 samples a line, one run each.

| | Before | After |
|---|---:|---:|
| Virtual shadow rows at rest, three periods of 15 s (ms) | 7.7, 9.7, 14.5 | 4.3, 4.9, 5.7 |
| Virtual shadow rows, walk then rest (ms) | 9.8, 10.3 | 5.0, 6.7 |
| Forward pass, walk then rest (ms) | 8.0, 8.5 | 11.0, 11.9 |
| All passes, walk then rest (ms) | 35.4, 35.2 | 34.9, 38.2 |
| Requested pages up to date, last rest | 9 of 233 | 41 of 236 |
| Trunks and leaves 12 s after the walk | coarse pieces | full detail |

- One level of the shadow maps asked for 285 MB of clusters, with 180 MB of room for all the views. Its pages
  never completed, each arrival made them stale, and the clusters of the camera lost their room.
  The pages now cut their casters coarser, by powers of two, until the measured demand fits. It took
  a factor of four here, for 90 MB.
- Casters also streamed the classic levels of meshes whose clusters were resident, about 500 MB
  that evicted each other. A caster now takes a classic level only when it is already resident.
- A page can take 60 ms. Pages that only refine a shadow wait until the frames gave that time back.
- The total does not fall: the camera now shades the detail it lacked. The pages still do not settle at rest.

### Views that take values only for the groups they can reach

Same fixture and host, 1d88ef4a2b against the same tree with the change below, one run each.

| | Before | After |
|---|---:|---:|
| Words asked by the casters of a frame, 12.1 M allowed | 30 M to 39 M | 0.4 M to 4 M |
| Virtual shadow rows at rest, three periods of 15 s (ms) | 4.9, 9.5, 5.4 | 4.7, 0.5, 1.8 |
| Virtual shadow rows, walk then rest (ms) | 7.4, 6.4 | 2.2, 0.6 |
| Requested pages up to date at the end | 22 of 231 | 233 of 233 |
| All passes, walk then rest (ms) | 40.3, 34.9 | 34.0, 32.0 |

- A view took four words for every group of its mesh, although a distant or coarse view only refines the last
  ones. Casters without room drew classic levels, whose streaming made the pages stale again.
- The tables now hold the largest error of the groups up to each one. A binary search finds the first
  group that a view can refine, and the view takes no words before it.

### Where the forward pass spends its time

Same fixture and host, ea4c54cc07, camera at rest. A throwaway build changed the shader from one frame to the
next inside one process, and each frame is compared with its neighbors. The base takes 10 to 13 ms.

| Part left out | Forward pass |
|---|---:|
| Probe gather of the ambient light | -31 % |
| Its cascades past the first one | -13 to -14 % |
| Soft filter of the shadows | -13 % |
| Probe gather behind the leaves | -9 % |

- Separate runs with a fixed resolution put the triangle and the material together near 2.4 ms.
- Compare variants inside one process. Between processes the same build varies more than these gains, and
  dynamic resolution hides them: a cheaper shader gets more pixels.
- No change was kept. std.prism.gi.178 lists the trials.

### Lit rectangles while the shadow pages wait

Same fixture and host, 8c7ad32a0c against the same tree with the change below. Full resolution, dynamic resolution off,
camera at rest. Six images from 24 to 44 s after the start, compared by blocks of 18 pixels with an image taken once
every page had been drawn. Two runs of each build, in opposite orders.

| | Before | After |
|---|---:|---:|
| Blocks more than 40 levels of 255 too lit | 7.9 %, 5.6 % | 2.6 %, 2.7 % |
| Mean excess of light, in levels | 12.7, 11.1 | 8.8, 8.6 |
| Mean lack of light, in levels | 9.8, 10.5 | 11.0, 10.5 |

- A wide penumbra looks for its casters two levels coarser. When that page was not drawn, the surface took the narrow
  filter, which shows the gaps between the leaves as full light. It now takes the next coarser drawn page.
- A shortage of seeds for the shadows made every page stale. Only the pages of the casters that lacked seeds are now
  drawn again, and the room of the seeds no longer shrinks while pages wait.
- Forward pass, both filters inside one process: ratios of 1.015 and 1.001, within the noise.
- The first run after a shader change compiles its pipelines for more than 20 s and still shows rectangles at 40 s.
- Some rectangles remain: std.prism.shadows.024.
