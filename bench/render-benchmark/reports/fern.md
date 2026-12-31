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
