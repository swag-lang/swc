# Hairstyle motion and optical references

The generator fits five grooms to the same pinned CC0 MakeHuman mesh. Use the
rest pose for surface comparisons and the wind clip for animation captures.

| Fixture | Curves | Controls per curve | Study |
| --- | ---: | ---: | --- |
| Straight | 1,920 | 13 | Longitudinal highlight, part and fine outer silhouette |
| Wavy | 1,920 | 13 | Highlight continuity as the strands change direction |
| Curly | 1,920 | 18 | Backlighting, successive turns and self-occlusion |
| Coily | 1,920 | 18 | Short tight curls and retention of volume during the gust |
| Braided | 2,100 | 18 | Alternating fiber directions and the inertia of the tails |

Each benchmark fiber represents a small lock. The widths deliberately cover more
area than a single human hair. The grooms author `prism:fiberUsesReflectance` so Prism interprets their
base color as appearance and derives the absorption of each fiber. Roots are fixed and damped Verlet guides carry
the followers. Length and bend constraints preserve the groom's form. Head and
neck collisions use ellipsoids. Inter-strand collisions are outside this model.
The gravity settling begins at time zero. Wind rises at 1.10 s and fades by
2.98 s. There are 25 USD point keys over four seconds by default.

## Generate and capture

Build the Release driver with the [render benchmark instructions](../README.md#build-and-run).
Run the commands below from the repository root with Python and NumPy. Download
the pinned [MakeHuman head source](https://raw.githubusercontent.com/makehumancommunity/makehuman/a8bc2d54ff0ac92e78ff71431b1023eda42bf482/makehuman/data/3dobjs/base.obj).
The generator verifies its SHA-256. The generated MakeHuman meshes carry the
[CC0 1.0 attribution](https://creativecommons.org/publicdomain/zero/1.0/).

```sh
python3 bench/render-benchmark/groom/styles.py --source "$bench/base.obj" --output "$bench/grooms"
python3 bench/render-benchmark/groom/capture.py --driver "$bench/out/prismbench" \
  --fixtures "$bench/grooms" --output "$bench/groom-captures"
```

FFmpeg encodes the numbered PNG frames. Use `--fps 15` for a 60-frame video. The simulation and USD stage keep their 30 Hz clock. The
`motion` record in each render log describes the frame and pass timings.
OpenUSD can export the generated text layers as smaller binary `.usdc` files.
The capture script accepts either encoding.

## Compare engines

Install OpenUSD's Python bindings for the pose extraction. Use Blender with
Cycles for the first offline reference. Mitsuba 3.7.1 provides a second curve
and hair BSDF implementation. Extract one pose from the same USD scene for both.

```sh
python3 bench/render-benchmark/groom/reference_input.py \
  "$bench/grooms/straight/rest.usda" "$bench/straight.npz"
blender --background --factory-startup --threads 4 --python-exit-code 1 \
  --python bench/render-benchmark/groom/cycles.py -- "$bench/straight.npz" \
  "$bench/cycles-straight.exr" --style straight --samples 256
python3 bench/render-benchmark/groom/mitsuba_reference.py "$bench/straight.npz" \
  "$bench/mitsuba-straight.png" --style straight --samples 256 --threads 4
```

Cycles writes scene-linear EXR. Multiply by 0.75 and use the benchmark
`benchimage.tone_map` when comparing to the Prism capture. The Mitsuba runner
applies those display transforms to its PNGs and writes independent half-sample
images for judging Monte Carlo noise. Cycles uses a finite point emitter for
each sphere light. Mitsuba samples the luminous discs with point emitters so
the sources stay out of the camera, and groups the strands into eight color
bins. Both preserve the authored strand control points and radii. Compare the
hair regions separately since the renderers use different skin and eye models.

## Straight-hair backlight study

The comparison uses a fixed 512 × 512 presentation and the authored rest pose.
The 95th percentile of display luminance in the backlit lock (columns 282–337,
rows 105–184) was 0.294 with the original Prism material, 0.723 with absorption
derived from the groom color, 0.839 with Cycles at 256 samples per pixel and
0.803 with Mitsuba at 192. The same statistic was 0.841 with a one-bounce
Cycles render. Turning Prism shadows off raised it to 0.421. Rendering Prism
at 1024 × 1024 and reducing to 512 × 512 raised the sampling quality at the
silhouette while the highlight stayed at 0.283. The strand density and hairline
remain properties of the groom.

The absorption fit follows Chiang et al., *A Practical and Controllable Hair
and Fur Model for Production Path Tracing*, with two radii as the transmission
distance for a crossing. Strand color in existing Prism materials represents
transmittance by default.

At 384 × 384 with four MSAA samples on lavapipe, three pairs of twelve warm
frames put the frame-time change between −2.75% and +0.85%. The forward pass
ranged from −2.04% to +2.25%. These timings characterize this software device.
The existing organic fixture produced an identical front image when rendered
with its original transmittance color.

A 1,024-sample Cycles replay and a 512-sample Mitsuba replay measured 0.838 and
0.801 in the same backlit region. Changing the offline sample budget moved the
percentile by less than 0.003 in each renderer.

## Layered wavy study

The layered cut uses finer tapered curves in locks with different lengths. Its
hairline is painted on the head mesh and the visible part follows the comb
direction. A shared settled pose starts both clips. In the wind clip, the head
stays still and spatially varying air drag bends the free lengths. In the turn
clip, the head rotates through +32° and −16° in still air. The guide integration
runs at 120 Hz in world space so the hair can follow the head with a delay.
Both clips have fixed roots and use length, bend, and analytic head, neck and
stand constraints. The solve does not include hair-to-hair contact.

Generate the three binary USD layers with NumPy and the OpenUSD Python module.

```sh
python3 bench/render-benchmark/groom/wavy.py --source "$bench/base.obj" --output "$bench/wavy-study"
python3 bench/render-benchmark/groom/capture.py --driver "$bench/out/prismbench" \
  --fixtures "$bench/wavy-study" --output "$bench/wavy-wind" --styles wavy --fps 24
python3 bench/render-benchmark/groom/capture.py --driver "$bench/out/prismbench" \
  --fixtures "$bench/wavy-study" --output "$bench/wavy-turn" --styles wavy --clip turn --fps 24
```

The `fixture.json` reports relative error against each guide's authored edge
length, root drift in head coordinates, and the 95th percentile of each guide
tip's maximum displacement. In the turn clip, this displacement measures
motion relative to a rigidly attached hair shape. Use `reference_input.py
--frame 35` on `turn.usdc` to compare the turned head in Cycles with the same
geometry and camera.

At the provided resolution of 2,048 curves and 17 controls per curve, the
root drift is zero in both clips. Guide tip travel at the 95th percentile is
69 mm in the gust and 56 mm relative to the head during the turn. The 95th
percentile of relative guide edge error is below 2.5% in both clips.
