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

For streamed vegetation, register a mesh response through [[Prism.WorldStreaming.setMeshWindSway]].
Before rendering, call [[Prism.WorldStreaming.advanceWind]] with the same time and a focus and
radius in render-local meters. The grid's integer cell coordinates keep the gust continuous after
a rebase. Nearby instances sway about their mesh origins on the ordinary instance path, so their
motion changes their bounds, depth, shadow casters and reprojection together. Out-of-range instances
return to their authored pose. The sway applies to each instance as a whole. A vegetation mesh
whose pivot is at its root remains attached there. Use independent vertex or joint deformation for
local branch and leaf motion or strand dynamics.

A live streaming target registered through [[Prism.WorldStreaming.registerCommands]] exposes
`prism.world.wind.set` and `prism.world.wind.sample` for configuration and diagnostics. The jungle
benchmark's `--wind` sets mesh responses for the vegetation and advances the field on its fixed
camera clock.
