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

## Prism and the close-up benchmark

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

A dedicated eye path can be checked in three independent tests before
integration. A camera sweep on the receiving plane measures pupil position
and the limbus under occlusion. A sweep of a small key light with the camera
fixed measures iris illumination and catchlight position independently.
A cropped face with the lids, wetline and lashes in place measures the seam
and tests what the refraction path does when the exit is invisible to the
camera. For the illumination sweep, a reference with converged refractive
caustics is needed to choose between a lightweight analytic approximation
and a preintegrated table.
