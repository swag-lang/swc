# Stream a height-field terrain

Use terrain regions for large, continuous ground surfaces. Each region stores a hierarchy of
square tiles, compressed independently for range reads. Every level is sampled from the original surface,
so a change of level preserves
heights at common lattice points. The coarsest tiles cover the longest distances. Nearby tiles
resolve finer geometry as their file ranges become resident.

## Cook regions offline

Define a [[Prism.TerrainSampler]] that reads elevations and linear albedo tints in absolute meters.
Use the same sampler and [[Prism.TerrainCookOptions]] on either side of a region boundary. A
sampler can read authored height data or calculate the surface procedurally. It must also supply
samples just outside each region to calculate normals. The material comes from the shared scene
catalog. Give it a base color, roughness and any normal or other maps through the regular Prism
material API. Use repeat addressing for the textures. Prism streams file-backed maps with the tiles
that use them. The per-vertex tints are stored with the geometry.

```swag
using Prism

func sampleTerrain(x, z: f64)->TerrainSample fail
{
    let height = 20 * Core.Math.sin(x * 0.012) * Core.Math.cos(z * 0.008)
    return {cast(f32, height), {0.35, 0.46, 0.26}}
}

var scene: Scene
try scene.writeTerrain("valley.terrain", {0, 0}, 6, ref sampleTerrain,
                       {cellSize: 64, quads: 32})
```

This produces a region 4,096 meters on a side. The finest samples are two meters apart. Adjacent
regions start at offsets of 64 finest cells. Cook regions independently to keep staging bounded.
Use the region index limit to bound metadata. Each tile has a skirt calculated from the
edge heights that can meet it across the cascades. Prism keeps the authored tile geometry intact
when streaming it into the camera and shadow passes.

## Cook geometric displacement at several scales

Set [[Prism.TerrainCookOptions.displacement]] to add a vertical offset to the terrain mesh. A
[[Prism.TerrainDisplacement]] receives the spacing in meters of the cascade it is cooking. Remove
features whose wavelength is too small for that spacing. Prism uses the displaced mesh to build
normals and edge coverage, and to draw the terrain in the camera, shadows and traced proxies.
The runtime streams the resulting tile just as it streams the original height field.

Use a normal and roughness map for grains smaller than the finest geometry. For loose stones or
objects that cast distinct silhouettes, use shared meshes and [[Prism.Scatter.cellPlacements]].
## Advance the cut between frames

Open a [[Prism.TerrainRegion]] on a loading thread. Opening reads the index. Keep the region file
available while the renderer holds its catalog. Mount the prepared index on the renderer thread.
Use a [[Prism.Renderer]] created with `streamOnUpload` disabled and a matching [[Prism.RenderWorld]].

```swag
var terrain = try Prism.TerrainStreaming.create(ref renderer, ref world, {0, 0}, 64, 6)
var prepared = try Prism.TerrainRegion.open("valley.terrain", 64)
try terrain.mount(ref prepared)

// Between successive frame submissions. Coordinates are absolute finest cells.
let budget = try terrain.update(cameraCell, elapsedSeconds)
try renderer.render(ref world, camera, target, {})
```

Use [[Prism.TerrainStreaming.mountStep]] to distribute index insertion across frames. Call
[[Prism.TerrainStreaming.reserveTiles]] during loading to allocate catalog capacity ahead of time.
The residency and request limits in [[Prism.TerrainStreamingOptions]] cover visible tiles, pending
loads and retained parent tiles. Set the render device's byte budgets for geometry and textures as
for other world cells. When a region leaves the coarse window, Prism releases its requests and the
assets no other cells use. The region index stays mounted so it can be revisited.

The camera transition waits for the replacement's drawable data and, when traced proxies are
active, for their publication. Directional shadows and traced lighting select the same side of
that transition through Prism's world-cell visibility rules. Choose a renderer quality with the
GI technique required by the scene. The terrain controller does not change those settings.

Convert a camera position to a finest cell using floor division. With very large world coordinates,
store camera positions in double precision or as absolute cells plus a local offset. Use
[[Prism.TerrainStreaming.setGridOrigin]] when the render origin changes, and transform the camera,
lights and other render objects into that same local coordinate system.
