# Light the scene

## Atmospheric lighting

`RenderSettings.solarSky` supplies atmospheric dome illumination and one direct solar source. It
is enabled by default with the terrestrial profile at local noon. The procedural sun lights scene
surfaces and participates in shadows and global illumination; Prism does not draw a solar disk.

Choose a scattering profile and tint the direct source with linear RGB values:

```swag
renderer.settings.solarSky.atmosphere = .Hazy
renderer.settings.solarSky.sunColor = {1, 0.65, 0.3}
renderer.settings.solarSky.hour = 17.5
```

`SolarAtmosphere.Clear`, `.Terrestrial`, and `.Hazy` set both the Perez sky distribution and
the attenuation of direct sunlight. Hazy air dims the direct beam and shifts it toward warmer
colors, especially when the sun is low. [[Prism.SolarSkySettings.sunColor]] tints both the direct
light and the atmospheric dome.

The procedural sun replaces the first live directional scene light. That light's horizontal
bearing rotates the sky and sun together. When the scene has no live directional light, Prism
adds the sun at its default bearing. The other directional lights retain their
[[Prism.Light.color]] and direction.

Prism keeps up to four directional sources for raster lighting, shadows, fog lighting, and
global illumination. It ranks them by the sum of their linear RGB intensities after the solar
replacement and breaks ties in scene slot order. Water uses the selected procedural sun
when available, or the brightest selected directional light.

Set [[Prism.RenderSettings.environmentIntensity]] to zero to turn off dome lighting while
keeping the direct lights. Disable [[Prism.RenderSettings.solarSky]] to use the authored
directional lights with the studio environment or a panorama set through
[[Prism.Renderer.setEnvironment]].

Set [[Prism.VolumetricFogSettings.inscattering]] to use [[Prism.FogInscattering]] colors in
the fog. The ambient color appears with the opacity of the medium. The directional color
appears when the ray travels past its start distance and approaches the direction of the
brightest directional light. Both colors apply to opaque and blended surfaces and to the sky.

## Limit the lights sampled at probe hits

In scenes with at least 64 local lights without an authored range, set
[[Prism.GlobalIlluminationSettings.unboundedLightSamples]] to cap the number of these lights
that each non-fixed probe ray evaluates at a hit. For example, a value of 8 draws eight lights
from an indexed set of hundreds and divides each contribution by its probability of selection.
Fewer samples lower the number of visibility queries and can increase noise, especially when
nearby and distant lamps deliver very different amounts of light. Zero keeps exhaustive
evaluation. Directional lights, authored ranges and fixed probe rays keep their exact queries.

## Attach an irradiance atlas

Add one [[Prism.BakedIrradiance]] for each mapping from mesh UVs to the atlas. Assign its index to
[[Prism.Node.bakedIrradiance]]. Two nodes may place the same mesh and read different regions of the
same atlas texture. Supply the chosen UV set on every primitive of the mesh. Use a separate node
when a placement needs its own region.

```swag
let binding = cast(u32, scene.bakedIrradiance.count)
scene.bakedIrradiance.add({map: {texture: atlas, texCoord: 1,
                                transform: {scale: {0.5, 0.5}, offset: {0.5, 0}}}})
scene.nodes[placement].bakedIrradiance = binding
```

Store indirect irradiance in the atlas. A resident atlas supplies the diffuse indirect term, and
punctual lights still illuminate and cast shadows on its receivers. Leave padding in the atlas
around each UV island for the levels used at a distance. An [[Prism.ImageFile]] can supply the
atlas through the renderer's image streaming budget. A placement uses the scene's dynamic
indirect diffuse lighting until its atlas has a resident level.

A [[Prism.BakedIrradianceDirection]] can point at a second texture with linear directional
coefficients in the same UV layout. Decode the texel with the declared scale and offset.
Its RGB and alpha supply the world-space normal coefficients and the constant term of the
irradiance multiplier. When that texture streams, Prism uses the diffuse atlas on its own
until the coefficient map becomes resident.

Set [[Prism.BakedIrradiance.shadowMap]] to bind a [[Prism.BakedShadowMap]] on the same UV set.
The shadow map can have its own atlas transform and can stream independently of the lightmap.
Each linear signed-distance channel attenuates only the light with the matching
[[Prism.Light.bakedShadowKey]]. Dynamic shadows still apply. If the atlas has no resident
level, the light uses its dynamic visibility alone.

Set [[Prism.Scene.bakedLightVolume]] for a level with an authored irradiance field. Prism
reads the three-band harmonics of the brick holding a receiver and evaluates diffuse lighting
for its world-space normal. A resident surface lightmap takes precedence. Outside the volume,
the ordinary dynamic indirect lighting applies. The volume uses bounded resident 3D textures
and shares them among all receivers.

## Place reflection captures

Add a prefiltered [[Prism.ReflectionCube]] to [[Prism.Scene.reflectionCubes]] and reference it
from a [[Prism.ReflectionCapture]] in [[Prism.Scene.reflectionCaptures]]. Set its world-space
box, or set a sphere with a positive radius and its own center. Both use a separate optical center
and orientation. The renderer projects the reflection against the volume's boundary, reads a
mip by surface roughness, and blends overlapping captures by their distance from each boundary.
The sky and probes fill any uncovered share. Screen and scene reflections keep the coverage of
their hits.

The cubemap data contains each mip's six faces in [[Gpu.TextureView]] order. All placements of a
resident cube share one GPU copy, and the capture sampler uses its baked roughness levels directly.
A cube in a format the device cannot sample leaves the normal environment fallback.
If GPU memory is insufficient during an interactive scene upload, the renderer uses the remaining
captures and fills uncovered areas with the sky and probes. If the capture table itself cannot
fit, the sky and probes fill all areas. Uploading the scene again retries the missing captures.
Thumbnail uploads report the memory error.

Use [[Prism.Renderer.setReflectionCaptureMemoryBudget]] to control resident capture texels while
the scene is open. Cubes fit in placement order and each cube's mip chain enters or leaves as a
unit. The next frame or [[Prism.Renderer.serviceStreaming]] publishes the new captures. A refused
base image or mesh upload can temporarily evict all captures in an interactive renderer. When
streaming clears that pressure, those renderers use their CPU copies to restore one cube per
streaming step with upload time available.

## Supply a material reflection map

Assign a texture to [[Prism.TextureSlot.Reflection]]. The material reads it by the reflected world
space direction, with the same panorama axes as the environment. [[Prism.Material.reflectionSphereMap]]
selects the mirror-ball projection. [[Prism.Material.reflectionStrength]] controls how much of the
material's reflected environment comes from the map. The material still shades direct light and
uses its roughness when reading the reflection image.
