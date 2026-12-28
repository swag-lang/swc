# Render oceans, beaches and rivers

Give a view one or more [[Prism.WaterSurface]] values through [[Prism.RenderView.waterBodies]].
Advance [[Prism.RenderView.waterTime]] in seconds as you submit frames. The view borrows the
array for the call to [[Prism.Renderer.renderViews]]. Water uses world XZ for the surface and world
Y for elevation, with one world unit per meter.

A scene opened through [[Prism.View]] can store its authored bodies in
[[Prism.Scene.waterSurfaces]]. Pass the water animation time to [[Prism.View.request]] to
advance those surfaces. Requests that omit the time show the same phase.

```swag
let bodies: [2] Prism.WaterSurface = [
    {geometry: .Ocean, wavelength: 9.5, waveHeight: 0.29,
     shore: {slope: 0.145, period: 3.7, runup: 0.22}},
    {center: {2.4, -13.6}, halfSize: {6.8, 13.2}, elevation: 0.055,
     current: {0.15, 1.7}, wavelength: 2.1, waveHeight: 0.046},
]
var views: [1] Prism.RenderView = [
    {view: view, target: target, camera: camera, settings: settings,
     waterBodies: bodies, waterTime: 1.4},
]
try renderer.renderViews(ref world, views)
```

Set the camera's scene radius to cover the distance where you want the ocean to meet the
horizon. On a device with storage images, the ocean uses three FFT bands for displacement
and crest compression. The camera-centered grid stitches rings of different sizes and fades
wave bands as their spacing grows. Bounded surfaces and devices without the FFT capabilities
use directional Gerstner waves. Near the beach the ocean transitions to localized wavelet
packets. Their carriers use shallow-water travel time along the shore slope, and the foam
trails decay behind each breaking crest. Depth controls attenuation and foam where the surface meets
opaque geometry. Author a beach slope and offshore direction to add breakers and swash there.
For a river, model the banks and bed as geometry and set a current along the reach. The current
advects the surface detail and foam in meters per second.

Absorption and scattering are linear RGB coefficients per meter. Raising the red absorption
coefficient for a clear body makes deeper water more blue-green. Set [[Prism.WaterSurface.turbidity]]
to control how quickly suspended matter hides submerged detail. This is an extra attenuation
coefficient in inverse meters, with zero for clear water. At `0.9` the particles alone transmit
about 41 percent of direct light over one meter. [[Prism.WaterSurface.turbidityTint]] sets the
linear RGB fraction that the particles scatter back into the water. Use a dark olive tint for
an organic pond and a warmer tint for mineral silt.

| Water | `turbidity` | `turbidityTint` (linear RGB) |
| --- | ---: | --- |
| Clear lake or stream | `0` | Inactive |
| River carrying silt | `0.9` | `{0.60, 0.51, 0.32}` |
| Stagnant pond | `3.4` | `{0.31, 0.44, 0.16}` |

For still water, set the current and wave height to zero and keep capillary slopes low.
Water caustics reconstruct opaque receivers from scene depth and project them toward the
sun to find the refracting patches. The directional shadow map supplies sun visibility
at those patches. The shallow-water field rejects dry patches and limits paths through
the bed. Its stored curvature and the capillary map estimate light focusing. A half-resolution
projection is filtered against opaque depth before it enters the water scene capture, keeping
caustics from leaking across depth edges. Water seen from above and the underwater camera
share the captured radiance. Extinction uses the body's absorption, scattering and turbidity.
Depth and pixel footprint fade the detail. Calm water with no capillary slopes produces no
focusing pattern.
The prefiltered environment supplies off-screen reflection. Nearby detail comes from
opaque depth along a projected ray. At grazing angles Prism traces a filtered reflection
direction and keeps the finer wave slopes for Fresnel and sun glints. It checks the
intersection in world space and fades screen hits toward the screen edge and trace limit.
Set [[Prism.WaterSurface.reflectionDistance]] to zero to use the environment alone.

Prism captures the opaque HDR scene once per view that draws water. Every body reads that
capture. When the camera enters water, the renderer also attenuates and scatters light
on the camera's side of the interface. Opaque geometry that hides the surface receives
the same depth-dependent color. When the perspective near plane straddles the water,
Prism rasterizes the part of the same displaced mesh between the eye and the near plane.
Its last crossing identifies air or water at the start of each visible ray. The mask
uses the view's multisample coverage. Beyond the near plane, the surface draw ends the
water segment at its geometric depth. The shared capture contains opaque geometry and sky.

The timings of the capture, FFT axes, surface and camera medium are visible in
[[Prism.FrameStats]].

The test fixture `tern-inlet.gltf` contains a tidal sand shelf, offshore skerries, a lighthouse,
a timber pier and a winding river channel. Its `extras.prismWater` object records the intended ocean and river settings.

From the repository root, render the fixture's camera views.

```sh
swc run -f bench/render-benchmark/water/water-preview.swgs -bc release \
  --run-arg std/modules/prism/tests/fixtures/gltf/tern-inlet.gltf \
  --run-arg path/to/captures
```

Use the `waterline` capture to replay the same path alongside the rocks, through
the surface and back into air. Choose `waterline-split` to hold the camera at the
moving waterline. The timed captures log the scene copy, water surface, camera
medium, full GPU frame and waterline mask, in milliseconds.

```sh
swc run -f bench/render-benchmark/water/water-preview.swgs -bc release \
  --run-arg std/modules/prism/tests/fixtures/gltf/tern-inlet.gltf \
  --run-arg path/to/captures --run-arg waterline \
  --run-arg 960 --run-arg 1 --run-arg 96
```

## Simulate breaking waves and river foam

Use [[Prism.ShallowWater]] with a bed sampled at the centers of an XZ grid. Set its boundary
levels, incoming waves and river flow in [[Prism.ShallowWaterDesc]]. Advance the simulation with
each frame's elapsed time before drawing. The solver wets and drains cells as waves pass over the bed. The same
water flux carries the foam, and [[Prism.ShallowWaterDesc.foamLifetime]] controls how long its
coverage persists. Hydraulic fronts and shear layers generate foam. The fragment shaders
use the simulated velocity to align surface detail and carry small foam filaments along it.

```swag
var simulation = try Prism.ShallowWater.create(grid, bed, quality)
var field      = try Prism.ShallowWaterTexture.create(gpu, ref simulation)
var body       = Prism.WaterSurface{geometry: .Ocean, simulation: field.surface()}

// Before each draw that uses body, while field remains alive on the same device.
discard try simulation.advanceFrame(deltaSeconds)
try field.update(ref simulation)
view.waterTime = simulation.displayTime()
```

Pass the renderer's [[Prism.RenderQuality]] as `quality`. `UltraHigh` and `Reference` use
limited wave reconstruction in wet reaches. The texture and water effects follow the
display time between the last two solved states. Use [[Prism.ShallowWater.advance]] for
warm-up to a specific simulated time.

The simulated region uses its own elevation, wet depth, foam and velocity. A transition at the grid
edge blends back into the open-water spectrum. An ocean keeps a denser mesh near the camera
when it draws a simulated patch. Keep the numerical grid around the coast and river to limit
simulation work. The solver models surf bores and runoff as a depth-averaged flow. A plunging crest uses the
tracked front to fold the visible surface locally.

Tern Inlet's `extras.prismShallows` names the world-space meshes used for its bed and holds the
grid and boundary forcing. To capture a five-second sequence at 24 frames per second, pass
`surf`, `beach` or `estuary` and a frame count to the preview tool.
Use `caustics` to look down onto the shelf, `caustic-shelf` to see its opaque bed from
underwater and `caustic-dive` to follow it through the waterline. Use `grazing` for a pan
along the rocks at water level. A nonzero timing argument
prints per-frame water-pass times. The shoreline shots also report time to advance and
upload the field. The example uses Swag shaders.

```sh
swc run -f bench/render-benchmark/water/water-preview.swgs -bc release \
  --run-arg std/modules/prism/tests/fixtures/gltf/tern-inlet.gltf \
  --run-arg path/to/captures --run-arg surf \
  --run-arg 1280 --run-arg 0 --run-arg 120
```

## Render a stream and a lake

Set a river's inlet stage and inward speed with [[Prism.ShallowWaterBoundary]]. Where a
river drains out of the grid, a transmissive open edge continues its local flow. Model
riffles and cobbles as part of the bed to split the current. An incoming current
aerates where a steep step blocks most of its depth, including when water flows over
the top. That foam travels around the obstacle and persists downstream. Opposing
currents can generate foam at their meeting point even when the net flow there is
slow. A steady current sliding past a dry bank stays clear. In the shader, low
concentrations appear as scattered flecks. Give an obstacle several simulation cells
across so the water can resolve both sides. Use a
bounded [[Prism.WaterSurface]] over the grid and choose absorption and scattering for the
water's clarity and color. [[Prism.WaterSurface.rippleStrength]] controls capillary slopes
independently of the solver's waves. Lower it for a sheltered lake.

For a lake, leave the boundaries closed and place dry banks around the basin. A still
lake retains a level surface over an uneven bed. Use [[Prism.ShallowWater.disturb]] to
send a localized wave through the basin after a gust or an object strikes the surface.
The impulse changes momentum while preserving the amount of water in the basin.

The `alder-run.gltf` and `alder-lake.gltf` fixtures use the same path as Tern Inlet. The
river capture looks upstream across gravel riffles. On the same fixture, `river-contact`
shows the flow splitting around a boulder at water level. The lake capture starts still
and emits a radial impulse in the foreground. Invoke the preview with the `river`,
`river-contact` or `lake` shot and the corresponding fixture.

## Retain wetness after the water recedes

Set [[Prism.ShallowWaterDesc.dryingTime]] to the wetness decay time in seconds. A wave wets the
bed and adjacent rock faces up to the water height it reaches. After the water drains, the
remaining wetness fades to about 37 percent over one drying time. Use
[[Prism.Material.wetnessResponse]] on lit, opaque terrain and rock materials to control how
much the damp surface darkens and smooths. A response of zero leaves the material outside the
layer. The lighting passes shade the resulting material with the normal scene lights and shadows.
At the moving waterline, the live level confines the wet film to exposed sand and rock.
The submerged bed contributes its regular shading to refraction through the water.

The simulation supplies a world-space field of recent water contact. The material response is
shared by the raster passes and independent of how that field is produced. Pass
[[Prism.ShallowWaterTexture.surfaceWetness]] to [[Prism.RenderView.wetnessFields]] to show retained
wetness in a view of the solids alone. A view that draws the simulated water receives its field
automatically. Tern Inlet uses an eight-second drying time. Its preview applies the layer to the materials named in
`extras.prismShallows.wettable`. Use the `backwash` shot to see the wet mark in the retreating surf.

## Draw a plunging breaker

Set up a [[Prism.WaterBreakerZone]] over the beach. After advancing the solver, use
[[Prism.ShallowWater.breakingWave]] to find the approaching crest and pass the result in
[[Prism.WaterSurface.breaker]]. Call [[Prism.ShallowWater.entrainBreakerFoam]] before uploading
that frame. The solver samples the front along its span, using the local rise, depth and
shoreward speed to fit the position, height and turning phase of each section. The renderer
folds the water mesh along that profile and the impact deposits foam along the same sections.
The water flux carries that foam in the retreating flow. The crest shares the water material,
depth and silhouette. A calm reach leaves the deformation inactive.

For airborne droplets, keep one [[Prism.WaterSprayEmitter]] per breaking reach. Call
[[Prism.WaterSprayEmitter.spawn]] after a simulation step with the same crest used for foam.
The emitter samples the wet impact line and writes into a caller-owned buffer. Feed that
prefix to [[Prism.ParticleSystem.emit]] or [[Prism.GpuParticleSystem.advance]] once per step.
Step the particles with gravity and world wind. The renderer lights the droplets with the
scene and fades them near opaque geometry. This setup estimates the flight time at emission.

Use the Tern Inlet fixture and the `breaker` or `backwash` shot in the preview tool to
record the crest or isolate its foam on the beach. A positive timed-frame count
on the `breaker` shot times two renders of the last displayed state. The baseline draws the
height field, and the second run measures the local deformation with the same camera and target.

```sh
swc run -f bench/render-benchmark/water/water-preview.swgs -bc release \
  --run-arg std/modules/prism/tests/fixtures/gltf/tern-inlet.gltf \
  --run-arg path/to/captures --run-arg breaker \
  --run-arg 1280 --run-arg 32 --run-arg 40 --run-arg=--measure
```

Breaker shots include airborne droplets. Choose `spray-detail` for a beach-side view of the
impact and the ensuing backwash. Use 72 capture frames to include the reflux. Use
`--measure` for per-frame solve, texture update, spray and render timings, or
`--snapshot` for a single image of the last frame.
