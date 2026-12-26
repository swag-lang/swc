# Render scene particles

Use a [[Prism.ParticleSystem]] for small effects such as smoke puffs, dust, and sparks. Advance it
once per simulation step. Pass the live sprite slice to each [[Prism.RenderView]] that shows the
effect. Each view culls and orders the sprites for its own camera. A caller that already simulates
an effect can fill the view with its own [[Prism.ParticleSprite]] values.

```swag
var smoke = try Prism.ParticleSystem.create(256)
discard try smoke.emit({sprite: {position: {0, 0.3, 0}, radius: 0.15,
                                 color: {0.4, 0.35, 0.3, 0.6}, softDistance: 0.15},
                       velocity: {0, 0.8, 0}, lifetime: 1.5, radiusScale: 3})
try smoke.advance(1.0 / 60, world.windSample(), 1.2, {0, 0.15, 0})
request.particles = smoke.sprites()
try renderer.renderViews(ref world, [request])
```

Sprites have a soft radial profile. Color is linear albedo and opacity. Raise emission for
sparks that should stay visible without local lighting. The sprites receive the scene lights,
diffuse probes, and integrated fog. When the view has sampled opaque depth, a nonzero soft
distance fades intersections against it. Sprites contribute to the view's reactive transparency
mask when temporal rendering uses one.

The view can compose sprites in the same alpha layers as transparent meshes. For glass it uses
the available pane depths to compose sprites before and after the refractive copies. If the
view cannot capture pane depths, ordering in mixed transparency uses draw depth.

Register the operations of a live system with [[Prism.ParticleSystem.registerCommands]] to
inspect its live count or clear it from a tool.

## Simulate dense sprite effects on the GPU

Use one [[Prism.GpuParticleSystem]] as a pool for sprite effects on the same Vulkan device.
Feed it a batch of [[Prism.ParticleSpawn]] values once per simulation step. Several cameras can
reference the same pool. Each view compacts its visible sprites into the shared draw format on
the GPU and submits that list indirectly to all of its alpha layers.

```swag
var sparks = try Prism.GpuParticleSystem.create(device, 8192)
let burst: [1] Prism.ParticleSpawn = [
    {sprite: {position: {0, 0.3, 0}, radius: 0.04, emission: 4},
     velocity: {0.5, 1, 0}, lifetime: 0.8}]
try sparks.advance(1.0 / 60, world.windSample(), 1.2, {0, -0.5, 0}, burst)
request.gpuParticles = ref sparks
try renderer.renderViews(ref world, [request])
```

Each step reclaims expired sprites, then takes the first spawns that fit. Set the capacity
from the expected overlap of bursts and lifetimes. Subsequent steps and view culling dispatch
against the live count on the device. Clear and re-emit in the new coordinates if the
render-world origin moves. Lighting, diffuse probes, fog, depth fade, and glass composition
use the same particle draw as CPU sprites and ribbons.

The pool allocates two simulation lists of 64 bytes per slot, alternating source and destination,
and reserves 48 bytes of draw records per slot per view. Spawn uploads reuse two staging slots
sized to the batches they receive.

For effects with a known envelope, pass a render-world box to [[Prism.GpuParticleSystem.setBounds]].
Include the complete billboards at their widest, with room for their motion for the views about
to draw. A box beyond the camera skips the effect's drawing work. An on-screen box crops the
clears and resolves of the alpha layers. Use an empty box for effects with unknown bounds.

Set [[Prism.RenderView.gpuParticleCoveragePixels]] to cap the sum of clipped sprite rectangles
in internal render pixels. A value of zero leaves the budget unlimited. Overlapping rectangles
are charged separately, so the estimate accounts for overdraw. The GPU admits a prefix of the
view's live list that fits the budget after culling and skipping sprites too large to fit alone.
All pane captures consume this same admitted list. The budget counts each rectangle once, even
when the sprite crosses a pane.

```swag
try sparks.setBounds({min: {-2, -0.5, -2}, max: {2, 2.5, 2}})
request.gpuParticleCoveragePixels = 18_000
try renderer.renderViews(ref world, [request])
let stats = try renderer.readGpuParticleStats(request.view)
```

[[Prism.Renderer.readGpuParticleStats]] reads the last draw's counts on demand. The normal
render path keeps them on the GPU. Use [[Prism.Renderer.registerGpuParticleViewCommands]] to
expose them through `prism.particles.viewStats`.

Check [[Prism.GpuParticleSystem.isSupported]] for device capability. The view must use ordered
alpha capture at one sample and fit its storage budget at the internal resolution. Glass also
requires a captured pane depth. The second pane uses the existing mixed-layer budget, including
the capacity of the borrowed pool. Choose a CPU system for views using sorted transparency or
for effects that need to read particles in gameplay. Use
[[Prism.GpuParticleSystem.registerCommands]] to inspect the pool capacity and clear its contents.

## Leave a ribbon behind a moving effect

Keep one [[Prism.ParticleTrail]] per moving head. Advance it once per simulation step with the
head's current position, width, and color. The retained points taper as they age, and the head
continues to move between stored samples. Advance without a head after the emitter stops.
Clear the trail before moving the emitter to a disconnected position.

```swag
var trail = try Prism.ParticleTrail.create({lifetime: 0.6, spacing: 0.025,
                                           emission: 4, softDistance: 0.1})
try trail.advance(1.0 / 60, Prism.ParticleTrailPoint{position: {0, 1, 0}, radius: 0.05,
                                                    color: {0.25, 0.6, 1, 0.9}})
let paths = [trail.strip()]
request.particleTrails = paths
try renderer.renderViews(ref world, [request])
```

An authored path such as a lightning branch can supply its own [[Prism.ParticleTrailStrip]].
Prism joins the segments into a camera-facing ribbon and interpolates color and width along it.
The ribbon uses the same scene lighting, fog, depth fade, and glass layers as sprites. When
ordered alpha capture is unavailable, each segment is sorted by its midpoint with other
transparent draws. Split long segments when finer depth ordering matters. The history, strip
size, and total points per view are bounded. Use [[Prism.ParticleTrail.registerCommands]] to
inspect or clear a live trail.

## Use a volume for close smoke and fire

Use [[Prism.ParticleSystem.emitVolume]] for a smoke puff with depth, or for the glowing core of
an explosion. Set its extinction, RGB emission per meter, and the strength of the detail noise.
The same update that moves a sprite moves a volume, expanding it and fading its optical values.

```swag
discard try smoke.emitVolume({volume: {position: {0, 0.3, 0}, radius: 0.4,
                                       density: 1.8, emission: {4, 1, 0.1}, turbulence: 0.7,
                                       noiseScale: 1.4, noiseSeed: 17},
                             velocity: {0, 0.9, 0}, lifetime: 1.2, radiusScale: 2})
request.particleVolumes = smoke.volumes()
request.settings.volumetricFog.enabled = true
request.settings.volumetricFog.particleLimit = 8
```

The puffs add extinction and emission to the scene fog grid, so opaque geometry and
transparent surfaces see the same medium. The fog controls the resolution, range, lighting,
and shadow quality. A smaller tile size or more depth slices spends more work on the entire
grid. Keep the high-quality volumes for shots where that resolution is visible and use sprites
for the smaller details.

The renderer chooses at most 16 visible volumes per view. Lower
[[Prism.VolumetricFogSettings.particleLimit]] to set a tighter budget, or set it to zero to
disable the puffs. The grid only evaluates a puff in the coarse groups of cells intersecting
its bounds. Reprojection skips the current and previous footprints of these dynamic volumes.

Give neighboring puffs different [[Prism.ParticleVolume.noiseSeed]] values to vary their
patterns. Broad noise deforms the puff, a warped band adds billows, and fine noise erodes
the thinner edges. [[Prism.ParticleVolume.noiseScale]] changes the billow and erosion
frequencies relative to the puff radius. The pattern moves with the puff, and the shader
fades each frequency as the fog cells become too coarse to resolve it. For close views,
set [[Prism.VolumetricFogSettings.particleDepthSamples]] to two before increasing the
whole fog grid's depth resolution. This evaluates the density at two positions per cell
in the particle bins. A smaller tile size preserves lateral detail. A shorter fog range
can concentrate the depth slices around the effect if the scene permits.

With [[Prism.VolumetricFogSettings.particleSelfShadows]] enabled, the strongest direct
contribution at each occupied cell is attenuated through the selected puffs. The attenuation
fades as two lights approach equal strength. One analytic ray integrates the smooth spherical
envelopes. With two particle depth samples enabled, up to three noise evaluations refine the
strongest occluder on that ray. The other lights and the probes supply fill, and each puff's
own emission is integrated separately. Turn off particle self-shadowing to save the ray in
views with a smaller budget.
