# What contact shadows add

These three generated fixtures show the contribution of screen-space contact
shadows to the same render with its regular directional shadow maps. They
hold exposure, camera, materials, lighting and anti-aliasing constant. Ambient
occlusion, screen-space diffuse and screen-space reflection passes are off
for this comparison. All geometry is original and the three USDA files total
249 KiB before compression.

- **Courtyard** puts narrow bench feet and fasteners above grouted pavers.
- **Stairs** puts railing posts beside raised treads. A long ray stride can
  mistake the foreground steps and railing for occluders.
- **Planter** puts thin leaves, pot bases and debris near a tiled receiver.

Contact shadows are opt-in. The fast mode limits the depth allowance from a
march step to one depth texel. The refined mode can project an ambiguous
crossing and check its depth again. The view-relative distance and the
refinement are selected independently. A frame without contact shadows can
still keep its directional shadow maps.

## Reproduce

Build the Release driver as shown in the [render benchmark guide](../README.md#build-and-run).
The capture script writes the fixtures and timed images for that driver.
Use a benchmark Python with NumPy, Pillow and Mitsuba 3.7 for the separate
visibility check.

```sh
for scene in courtyard stairs planter; do
  python3 bench/render-benchmark/contact/capture.py "$scene" \
    --driver "$prismbench" --output "$bench/contact" \
    --modes maps fast refined --frames 10 --repeats 2
done
python3 bench/render-benchmark/contact/evaluate.py "$bench/contact"
```

The evaluator writes full frames, matching crops and `comparison.json`.
Green pixels in the final column of the crops are darkened by contact
shadows and occluded from the sun in the ray test. Orange pixels are
darkened and visible to the sun. Yellow indicates pixels near boundaries
or on surfaces that the evaluator could not classify reliably.

A pixel counts when any RGB channel darkens by at least 8 of 255 compared
with the image from the same scene using shadow maps alone. The evaluator
casts four camera rays per pixel through the identical meshes, and a
directional ray from each visible light-facing surface. It only classifies
the pixel as lit or shadowed if the four samples agree. This checks geometric
visibility independently of Prism. It does not estimate soft-light or
indirect-light contributions.

## Results

The table shows darkened pixels at 576 × 384 with Prism's 4096-texel shadow
atlas. The two middle columns count the subset classified by the geometric
test.

| Fixture | Mode | Confirmed shadow | Visible to light | All darkened |
|---|---|---:|---:|---:|
| Courtyard | Fast | 122 | 2 | 225 |
| Courtyard | Refined | 170 | 5 | 386 |
| Stairs | Fast | 45 | 7 | 225 |
| Stairs | Refined | 59 | 4 | 346 |
| Planter | Fast | 82 | 61 | 291 |
| Planter | Refined | 73 | 56 | 232 |

The contacts fill small gaps close to the feet, treads or pot rims.
The largest total here is 386 pixels, about 0.17% of the frame. The earlier
fast test without the depth bound darkened 272 fully lit pixels around the
stairs with the same camera and maps. Limiting the fast hit or confirming the
crossing reduces that error to 7 or 4 respectively.

On the eye at 30° with shadow maps, matching Release runs on the Vulkan
llvmpipe CPU driver gave 3.08 ms for the fast contact pass and 8.97 ms for
the refined pass. The pass is absent in the maps-only frame. The
[mounted-eye measurements](../face-contact.md#screen-space-contact-shadows)
describe the earlier version's small visual change with the maps on.

A separate planter capture with `--atlas 1024` confirms 120 pixels in fast mode
and 122 in refined mode, compared with 82 and 73 at 4096. The atlas change is a
controlled diagnostic. It did not turn the contact pass into a whole-frame effect.

## References

- Unity HDRP describes short ray marching in the depth buffer to pick up
  geometry that shadow mapping misses. It also documents retaining contact
  from small opaque meshes that skip the shadow map. [HDRP contact shadows](https://github.com/Unity-Technologies/Graphics/blob/master/Packages/com.unity.render-pipelines.high-definition/Documentation~/Override-Contact-Shadows.md)
- Godot Forward+ requires a project setting to opt in. Its manual documents
  the tradeoff between length, surface thickness and artifacts, and the loss
  of unseen casters. [Godot directional contact shadows](https://docs.godotengine.org/en/latest/tutorials/3d/lights_and_shadows.html#directional-contact-shadows)
- Filament leaves screen-space contact shadows off by default and identifies
  large scenes as their typical use. [Filament shadow options](https://github.com/google/filament/blob/main/filament/include/filament/LightManager.h)
- PCSS estimates the penumbra from blockers in the shadow map. This produces
  the physical cue of sharper shadows near a caster within the primary
  shadow system. [Percentage-Closer Soft Shadows, Randima Fernando](https://developer.download.nvidia.com/shaderlibrary/docs/shadow_PCSS.pdf)
