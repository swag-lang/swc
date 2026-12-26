# Eye rendering in Prism

## Capture, transport and real-time approximation

Disney Research's *High-Quality Capture of Eyes* (Bérard et al., 2014) is a
starting point for captured geometry and appearance. It separates the
sclera, cornea and iris. A corneal interface changes the apparent iris shape
with view angle, so a photograph of the iris observed through the cornea
cannot serve directly as its diffuse color. Its follow-up, *Lightweight Eye
Capture Using a Parametric Model* (2016), describes fitting a reusable eye
model from a simpler capture setup. These projects are references for
construction and validation. The Prism benchmark uses procedural geometry
and colors.

- [High-Quality Capture of Eyes](https://disneyresearch.com/publication/high-quality-capture-of-eyes/)
- [Lightweight Eye Capture Using a Parametric Model](https://disneyresearch.com/publication/lightweight-eye-capture-using-a-parametric-model/)

Unity HDRP provides a concrete production comparison. Its `Eye` shader
uses separate normals for corneal reflection and for diffuse light on the
iris. The cinematic path transforms incident light through the cornea,
then samples a preintegrated caustic at the intersection with the iris
plane. A lower-cost approximation is also implemented. The digital human
package separately treats the tear line at the lids and the localized eye
occlusion. Those are visible in a face shot even with a good isolated lens.
The digital human package uses the Unity Companion License for
Unity-dependent projects.

- [HDRP Eye shader](https://github.com/Unity-Technologies/Graphics/blob/master/Packages/com.unity.render-pipelines.high-definition/Runtime/Material/Eye/Eye.hlsl)
- [HDRP caustic lookup](https://github.com/Unity-Technologies/Graphics/blob/master/Packages/com.unity.render-pipelines.high-definition/Runtime/Material/Eye/EyeCausticLUT.hlsl)
- [Digital human package and license](https://github.com/Unity-Technologies/com.unity.demoteam.digital-human)

Separate acquisition work, such as *The Radiance Field in an Eye*, uses
images of real corneal reflections as a signal. It is a useful reminder
that shape and stability of catchlights are observable under changing
camera or light direction. This data and its trained representation are
independent of a material renderer comparison.

- [The Radiance Field in an Eye](https://github.com/HadiZayer/eyenerf)

## Baseline and the close-up benchmark

The existing Prism material projects a refracted camera ray onto an authored
local receiving plane. It then samples scene color, which already includes
the lighting of the opaque iris visible to the original camera. This
approximates pupil displacement and magnification. The source image lights the iris directly in air. Its visibility is limited
to the geometry the camera sees past the eyelids and sclera. Corneal
reflection roughness is a separate property.

The close-up fixture uses a 9,696-triangle eye with a shallow iris relief,
reproducible radial stroma and collarette, colored limbal pigment, and two
spherical lights. It keeps the same geometry, vertex colors, camera and
light placement in the OpenUSD and Mitsuba scenes. The compact eyes in
multi-character fixtures stay at 2,928 triangles each. Mitsuba models one
dielectric surface over the iris and pupil and uses the independent halves
of its path samples to show reference variance. Tears, eyelids and a
participating sclera are outside this isolated scene. The image is a paired optics benchmark. A configuration with strong
caustics needs its own convergence check for the reference.

```sh
python3 bench/render-benchmark/eye_reference.py --output "$bench/eyes" \
  --driver "$bench/out/prismbench" --size 256 --spp 768 --mode planar --label planar
python3 bench/render-benchmark/eye_reference.py --output "$bench/eyes" \
  --driver "$bench/out/prismbench" --size 256 --spp 768 --mode fixed --label fixed
```

The comparison reports display RGB MAE within the cornea and its outer band
at the limbus, full-frame SSIM, the reference sample split and Prism pass
timings. The enlarged viewport exposes the rim and catchlights at both
camera angles. Material masks on the [woodland portrait](stylized-portrait.md)
provide the complementary check with occlusion from the face.

At 256 × 256 with 768 reference samples per pixel and 1× Prism sampling:

| View | Cornea MAE, fixed → plane | Limbus MAE, fixed → plane | Limbus reference halves MAE |
| --- | ---: | ---: | ---: |
| Front | 0.1097 → 0.0530 | 0.1869 → 0.1011 | 0.0326 |
| Oblique, 30° | 0.0881 → 0.0449 | 0.1165 → 0.0682 | 0.0402 |

The plane improves the refraction of the detailed iris. The residual is
highest at the limbus. In Mitsuba, the sclera has a recess and a highlight
around the corneal edge that are weaker in the screen-space image. A trial
that removed reflection anti-aliasing from the refraction blur on the
compact eye changed the mean error by less than 0.0002 at either angle and
was discarded.

The native Swag shader path reproduced the GLSL comparison with Vulkan
validation on lavapipe. The maximum difference is one 8-bit RGB level
face-on and three levels obliquely. The cornea MAE changes by at most
0.000003 between the two shader languages.

## Separated corneal reflection and iris lighting

An authored matte iris or pupil can now receive its own light through a
spherical corneal cap. A two-step backwards trace finds the refracted
incident direction and estimates aperture coverage. The diffuse environment
uses the projected view factor of the aperture and the escape cone of the
interface. The transparent cornea still evaluates the independent GGX
reflection as it reads the shaded iris from the transmission image.

The optional direct caustic uses the paraxial convergence of the lens and a
radial profile with zero area mean. The profile redistributes the light
captured by the cap toward its center. The existing surface visibility query
still supplies scene shadows, so the approximation uses one light center
and does not trace a separate occlusion ray through the lens.

```sh
python3 bench/render-benchmark/eye_reference.py --output "$bench/eyes" \
  --driver "$bench/out/prismbench" --size 256 --spp 768 --mode iris --label iris
python3 bench/render-benchmark/eye_reference.py --output "$bench/eyes" \
  --driver "$bench/out/prismbench" --size 256 --spp 768 --mode caustic --label caustic
```

All rows use the same scenes, lights, material color, camera and reference
samples. The caustic run uses strength 0.25. A gain-only prototype raised the
limbus error to 0.1520 from the front and 0.1266 at 30°. The radial profile
avoids that broad brightening.

| View | Region | Planar projection | Separate iris | With caustic |
| --- | --- | ---: | ---: | ---: |
| Front | Cornea | 0.0530 | 0.0364 | 0.0363 |
| Front | Limbus | 0.1011 | 0.0622 | 0.0622 |
| 30° | Cornea | 0.0449 | 0.0331 | 0.0330 |
| 30° | Limbus | 0.0682 | 0.0472 | 0.0477 |

Each independent reference half also favors the separated iris at the
limbus. The caustic has little effect on these two views and slightly
increases the limbus error at 30°. `Material.iris.caustic` defaults to zero.

Both shader languages rendered the caustic case with Vulkan validation. The
maximum difference between GLSL and Swag was one 8-bit RGB level from the
front and four levels at 30°, where nine pixels differed by more than one
level. Unauthored planar controls were byte-identical to the prior renderer
in both views. The focused USD round-trip and layer parity tests passed.

### Cost of the separated path

Mesa lavapipe with LLVM 19.1.7 ran four warmed repeats of 45 frames per mode,
with the order reversed on alternating repeats. The driver used GLSL, two
rasterizer threads, 256 × 256 pixels and 1× sampling. Values are medians of
run medians in milliseconds. Vulkan timeline entries are software timings.

| View | Variant | Frame GPU timeline | Opaque forward | Transparent |
| --- | --- | ---: | ---: | ---: |
| Front | Planar projection | 91.01 | 54.15 | 19.79 |
| Front | Separate iris | 90.14 | 50.71 | 21.32 |
| Front | With caustic | 88.05 | 49.40 | 20.03 |
| 30° | Planar projection | 88.21 | 50.89 | 19.43 |
| 30° | Separate iris | 83.63 | 47.60 | 19.46 |
| 30° | With caustic | 82.19 | 45.92 | 19.12 |

The observed GPU time ranges overlap across variants. The separated iris
uses a matte response and therefore skips the ordinary specular integral at
the receiver. The timing variation is too large to isolate the cost of the
small concentration term or establish a hardware GPU speedup.

The camera sweep checks placement of the iris and the residual at the
limbus. A sweep of a small key light with the camera fixed would isolate
the convergence and catchlight motion. It requires a reference with
converged refractive caustics. An eye in a face with lids, wetline and lashes
adds a test of the seam and the screen visibility of refracted exits.
