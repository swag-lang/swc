# Sample a shared world wind

Set a [[Prism.WindField]] on the current [[Prism.RenderWorld.setWind]]. The field is an analytic
world-space velocity in meters per second. A mean flow carries a travelling longitudinal gust and
an oblique variation. Sampling needs a position and simulation time. It allocates no grid or
texture and does the same amount of work at any distance from the origin. A zero mean velocity
and zero gust speed leave the world calm.

Use the double-precision [[Prism.WindField.sample]] overload for absolute positions in a large
world. Consumers such as a cloth solver or groom simulation can copy [[Prism.RenderWorld.wind]]
once, then sample the same field at different anchors or simulation substeps. Each consumer owns
its response to the air velocity, including how rigid, damped or strongly attached it is.

```swag
try world.setWind({velocity: {3, 0, 1}, gustSpeed: 2, gustPeriod: 5, gustWavelength: 24})
let field = world.wind()
let airVelocity = try field.sample(12_000_000.0, 2.0, -8_000_000.0, 1.25)
```

For vegetation, set the peak branch bend and leaf flutter in [[Prism.Mesh.wind]] or on a
mounted catalog with [[Prism.RenderWorld.setMeshWind]]. A glTF mesh can supply both numbers
through `PRISM_mesh_wind`. The peak offsets are in mesh units. Motion builds from the
lowest local Y toward the canopy, where a shorter wave adds leaf flutter. Advance
[[Prism.RenderWorld.setWindTime]] at the simulation step before rendering.

The mesh's profile stays in its catalog. Placements and packed triangle pages stream as
usual, including their classic levels. Culling allows for the sum of both peak offsets. The
GPU evaluates the same pose for visibility, surface shading, picking and raster shadows.
Motion vectors evaluate the previous pose. Virtual shadow maps refresh the moving casters
while retaining static depth where they can. A view with wind uses mapped directional
shadows. Traced reflections and other ray consumers use the rest geometry.

For a groom or a cloth compute shader, get [[Prism.RenderWorld.windSample]] for the current
render origin, or call [[Prism.WindField.prepareSample]] with the simulation's own
double-precision origin and time. Upload the 64-byte [[Prism.WindSample]] as four consecutive
vectors of four and add the text of [[Prism.WindSample.shaderSource]] to the files of the
stage. Call `sampleWind` with the simulation point in meters relative to that origin.
The returned velocity is in world-space meters per second. The consumer controls drag,
attachment and integration. The same record can also be evaluated on the host.

The instance-sway API [[Prism.WorldStreaming.advanceWind]] remains available for moving a
whole placement around its pivot. The jungle benchmark's `--wind` advances the GPU mesh
profiles on its fixed camera clock.

A live streaming target registered through [[Prism.WorldStreaming.registerCommands]] exposes
`prism.world.wind.set` and `prism.world.wind.sample` for the shared field. Use
`prism.world.wind.mesh.set` and `prism.world.wind.mesh.get` for the catalog mesh response.
