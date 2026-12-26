# Mounted eye and eyelid contact

`humanhead.py` mounts the detailed refractive eye in both orbits of the
pinned CC0 MakeHuman head. The inner and outer margins of the MakeHuman
eyelids provide the attachment rails for 29 upper and 15 lower lashes per eye. The lower tear meniscus
bridges the inner lid and the globe with a narrow concave dielectric ribbon.
Both renderers use the same triangles for the eyes, skin, tapering lashes
and tear surface.

The full head uses 33,432 triangles. With the detailed eyes and existing
lids alone it uses 27,544. The added lashes use 5,280 triangles and the two
menisci 608. The stage exported as a USD crate is 365 KiB. See the [source
and license](organic.md) in the organic benchmark.

## Reproduction

Use the MakeHuman `base.obj` pinned in [`organic.md`](organic.md) and Mitsuba
3.7.1. `humanhead.py` retains the scattering skin of the face fixture. In
the close-up comparison both engines instead use rough, opaque skin so
subsurface sampling does not dominate the eyelid measurement. The rig has
two sphere lights and a constant sky.

```sh
python3 bench/render-benchmark/humanhead.py --source "$bench/MakeHuman-base.obj" \
  --output "$bench/HumanHead.usda"
python3 bench/render-benchmark/face_reference.py --source "$bench/MakeHuman-base.obj" \
  --output "$bench/face-contact" --driver "$bench/out/prismbench" \
  --width 416 --height 320 --spp 768 --samples 4 --mode full --label full
```

Run the comparison again as `--mode planar --label planar` to keep all
geometry and use Prism's prior planar projection without the separate
illumination on the iris. Run `--mode bare --label bare` to keep both
mounted eyes and the original lids and measure the cost of the new lash and
tear geometry against the full variant. The Mitsuba reference uses the
complete assembly in each comparison.

The masks classify the actual visible cornea, its outer band at 78–98% of
the limbal radius, and the first visible surface within 1 mm of either
inner lid rail. Red marks the limbus, green the upper contact, and blue the
lower contact. The separate meniscus mask marks first hits on the wet
surface. The comparison JSON reports display RGB MAE and independent
Mitsuba sample split MAE in those regions for both camera angles.

## Measured close-ups

The fixture used 416 × 320 pixels, Prism 4× MSAA and 768 Mitsuba samples
per pixel. Both Prism columns below use the full assembly at matching
exposure. The planar variant keeps the projected cornea and disables
only the separate illumination of the iris.

| View | Region | Pixels | Planar | Separate iris | Reference halves |
| --- | --- | ---: | ---: | ---: | ---: |
| Front | Limbus | 988 | 0.1050 | 0.0586 | 0.0217 |
| Front | Upper lid contact | 816 | 0.1542 | 0.1290 | 0.0081 |
| Front | Lower lid contact | 946 | 0.1942 | 0.1861 | 0.0436 |
| Front | Meniscus | 703 | 0.1813 | 0.1738 | 0.0533 |
| 30° | Limbus | 948 | 0.0928 | 0.0624 | 0.0257 |
| 30° | Upper lid contact | 784 | 0.1665 | 0.1443 | 0.0084 |
| 30° | Lower lid contact | 823 | 0.1925 | 0.1876 | 0.0402 |
| 30° | Meniscus | 581 | 0.1730 | 0.1679 | 0.0506 |

The separated iris reduces the error in the limbus beyond the reference
split in both views. The lower contact remains the brightest excess in
Prism. The meniscus shares that excess and the iris illumination adjustment
moves it only slightly. The underlying sclera and eyelid contact shading
remain a separate issue from iris refraction. The lashes occupy 90 primary
pixel centers from the front and 141 at 30°.

GLSL and Swag both rendered the full assembly under Vulkan validation and
agreed within one 8-bit RGB level in every channel at both views. The
standalone 365 KiB crate also rendered through Prism's USD importer.

## Cost of lashes and menisci

Four alternating A/B pairs of 28 GLSL frames after warm-up used two
rasterizer threads on Mesa lavapipe (LLVM 19.1.7), at the same
416 × 320 resolution and 4× MSAA. The bare variant retains the detailed
eyes and lids. Values below are medians of run medians in milliseconds.

| View | Pass | Bare | Full | Median paired delta |
| --- | --- | ---: | ---: | ---: |
| Front | Vulkan timeline | 276.0 | 304.0 | +10.9 |
| Front | Transparency | 35.1 | 38.5 | +1.7 |
| Front | Transmissive shadows | 8.7 | 12.2 | +3.2 |
| 30° | Vulkan timeline | 284.8 | 322.4 | +26.9 |
| 30° | Transparency | 36.4 | 42.0 | +3.3 |
| 30° | Transmissive shadows | 9.1 | 12.9 | +3.5 |

The total paired deltas range from −33.9 to +66.9 ms from the front and
from −40.2 to +72.3 ms at 30°. The transmissive shadow pass increased in
every pair, with a range of +2.3 to +4.2 ms from the front and +2.8 to
+5.2 ms at 30°. These are software-renderer measurements.

## Screen-space contact shadows

This section records the earlier always-refined experiment. Contact shadows
are now opt-in. The fast and refined modes, with the maps active, are measured
in the [courtyard, stairs and planter benchmark](contact/README.md).

The contact ray is capped by the world-space limit and the visible view
height at its receiver. This experiment uses `viewFraction` 0.4. Set it to zero
to use the world-space limit alone. Perspective views use the receiver's
depth and orthographic views use the view's constant height. The march
still uses eight samples at half resolution by default. When a sample
straddles a plausible intersection, the shader projects the candidate
back onto the depth image and checks the sampled surface there. The
depth allowance from that step is limited by the distance the ray travels
through one depth texel.

Release measurements compare against `716d1b6cbf`. The plane test uses a
32° vertical field of view, a camera 0.10 m from the receiver and a
directional light toward (0.66, −0.26, 0.70). The fixture has visible
blockers 0.10, 2.2 and 6.2 mm wide and a fourth blocker outside the image.
The reference is the analytic box intersection along the light ray.
A visible receiver pixel counts as shadowed when it loses more than 10%
of its linear brightness against the same render with shadows disabled.
Both versions use half resolution and eight samples, with shadow maps
and ambient occlusion disabled.

| Frame | Shadow pixels found before | Shadow pixels found after | Pixels darkened outside the reference before / after |
|---|---:|---:|---:|
| 416 × 320 | 258 / 3,520 | 1,341 / 3,520 | 13 / 0 |
| 832 × 640 | 1,157 / 14,079 | 5,424 / 14,079 | 77 / 2 |

The 6.2 mm block drives most of the gain. At 832 × 640 the 0.10 mm blocker
recovers 55 of 113 shadow pixels after recovering zero at 416 × 320.
Coverage of the 2.2 mm blocker falls from 169 to 114 pixels at the smaller
size and from 623 to 482 at the larger size. The offscreen blocker remains
unavailable to the depth ray. Scaling the geometry and the camera distances by four at
416 × 320 gives the same detection mask with the revised pass. The original
pass changes from 258 to 1,489 detected pixels on that pair of views.
The native integration test also checks the 16 mm gap and that a separate
raised plate leaves the ground under it lit at both contact-mask resolutions.

For the mounted eye, the directional rig uses the same lamp, sky, camera,
and image masks in Prism and Mitsuba. With shadow maps enabled, the
lower-lid mean absolute RGB error is 0.198217 → 0.198183 from the front
and 0.207325 → 0.207236 at 30°. The limbus error stays at 0.05455 and
0.05825. In the diagnostic without shadow maps, the lower-lid error rises
from 0.24490 to 0.26758 from the front and from 0.25147 to 0.26543 at 30°.
The shorter rays leave more of the lid gap lit in that comparison.
The Swag and GLSL results in the diagnostic differ by at most one 8-bit
RGB level, at 35 pixels from the front and 26 pixels at 30°.

The pass timings are medians of three alternating 22-frame runs per
version on Vulkan llvmpipe with two worker threads. The plane and blocks
use the Swag shader. The eye uses the GLSL shader at 30° with the directional
rig and maps disabled.

| Scene | Frame | Pass before | Pass after |
|---|---|---:|---:|
| Plane and blocks | 416 × 320 | 4.39 ms | 11.37 ms |
| Plane and blocks | 832 × 640 | 17.54 ms | 28.11 ms |
| Mounted eye | 416 × 320 | 4.08 ms | 9.84 ms |

The benchmark driver exposes `-contact-shadows`, `-contact-view-fraction`,
`-contact-distance`, `-contact-samples` and `-full-contact-shadows` for
a lighting rig. With `-screen-space true`, use
`-screen-occlusion false -screen-diffuse false -screen-reflections false`
to isolate the contact pass. Use `-shadows false` for the diagnostic
without shadow maps.
