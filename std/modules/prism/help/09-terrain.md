# Stream a height-field terrain

Use terrain regions for large, continuous ground surfaces. Each region stores a hierarchy of
square tiles, compressed independently for range reads. Every level samples the original surface
on a shared lattice. The coarsest tiles cover the longest distances. As finer file ranges become
resident, Prism selects enough geometry for the current view.

## Place local meshes above the ground

Each terrain region covers a complete square and represents a single ground elevation at each
horizontal position. Add bridge decks, rock arches and other surfaces above that ground as
regular meshes in the same [[Prism.RenderWorld]]. Leave enough clearance for the ground at the
coarsest permitted level and for any near-field relief.

For a passage below the surrounding ground, author that section of ground and the opening as
scene meshes. End the height-field regions at a boundary outside the opening and align the
mesh border to the neighboring height-field samples. Terrain regions have no per-tile cutout.
Use the mesh surface as the scatter receiver inside the opening.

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

## Paint a layered terrain material

Give an opaque material a [[Prism.TerrainMaterial]] palette of up to four materials from the
same scene. Paint their weights with [[Prism.TerrainSample.weights]] in your sampler, in RGBA
palette order. The sampler can mix authored maps with rules for slope, elevation or drainage.
Unpainted samples use the first layer. Use a single world-space sampler across region edges.

```swag
using Prism

var scene: Scene
scene.materials.add(Material{baseColor: {0.19, 0.22, 0.08, 1}, metallic: 0, roughness: 0.92})
scene.materials.add(Material{baseColor: {0.32, 0.26, 0.23, 1}, metallic: 0, roughness: 0.75})
scene.materials.add(Material{metallic: 0, terrain: {layers: [0, 1, NoMaterial, NoMaterial], triplanarPeriod: 8}})

func paintSlope(x, z: f64)->TerrainSample fail
{
    let rock = cast(f32, Core.Math.clamp((x - 500) / 100, 0, 1))
    return {height: cast(f32, x * 0.1), weights: {1 - rock, rock, 0, 0}}
}

try scene.writeTerrain("valley.terrain", {0, 0}, 6, ref paintSlope, {cellSize: 64, material: 2})
```

Each layer supplies base color, tangent normal and metallic-roughness factors and maps. To let
raised grains show through a blend, put normalized linear height in the red channel of the
metallic-roughness map and raise [[Prism.TerrainMaterial.heightBlend]]. Zero uses the paint
weights alone. Roughness is blended in GGX alpha space.

Set [[Prism.TerrainMaterial.triplanarPeriod]] to the same period in meters as
[[Prism.TerrainCookOptions.texturePeriod]] to project onto XZ, XY and ZY. The surface normal
weights those projections. Horizontal ground and vertical walls each favor their own plane,
with a smooth blend on slopes. The horizontal coordinates follow the shared UV lattice to keep
texture phases continuous through a render-origin shift. Zero uses UV0 alone. Choose transforms
that repeat by whole periods across that lattice. Raster and traced lighting sample the same
palette and projections with the appropriate texture footprint for each pass.

The terrain's layers enter streaming together when a tile requests them. Keep the referenced
materials and their textures in the uploaded scene catalog. Cook the region again when adding
layer paint to an existing region so its RGBA vertex values carry the new weights.

For broad albedo variation across repeated microtextures, set
[[Prism.TerrainMaterial.macroVariation]] before cooking. Two bands at eight and 32 base-texture
repeats modulate the same linear albedo in raster and traced lighting. Terrain cooking stores
the horizontal phase in UV0 modulo 256 repeats, across independently cooked regions and grid
rebases. A smooth warp also varies the coordinates of the layer maps and height samples to break
up short repeats. Recook existing packs when enabling the variation. Use repeat transforms whose scale
and rotation preserve the phase at that boundary.

## Cook geometric displacement at several scales

Set [[Prism.TerrainCookOptions.displacement]] to add a vertical offset to the terrain mesh. A
[[Prism.TerrainDisplacement]] receives the spacing in meters of the cascade it is cooking. Remove
features whose wavelength is too small for that spacing. Prism uses the displaced mesh to build
normals and edge coverage, and to draw the terrain in the camera, shadows and traced proxies.
The runtime streams the resulting tile just as it streams the original height field.

Use a normal and roughness map for grains smaller than the finest geometry. For loose stones or
objects that cast distinct silhouettes, use shared meshes and [[Prism.Scatter.cellPlacements]].

## Subdivide resident terrain on the GPU

Set [[Prism.TerrainStreamingOptions.tessellation]] and call [[Prism.TerrainStreaming.updateView]]
to refine the nearest tiles of the drawable cut. The device generates a finer lattice and its
indices from the resident tile. With two subdivisions, each square becomes sixteen squares.
The subdivision follows the original triangle planes, and initially preserves their heights.
As the patch comes in, Prism gradually raises small procedural stones. It reverses the morph
before removing a patch or handing that area to another streamed tile. It preserves the
original edges and skirts, including where adjacent patches use different levels of detail.
Paint and texture coordinates follow the same interpolation as positions.

The camera, depth pass and shadow maps draw the generated mesh. Traced lighting keeps using
the resident terrain proxy, so the added relief is a bounded vertical approximation for GI.
Choose [[Prism.TerrainTessellationOptions.relief]] at a scale suited to that approximation.
The normal raster surface can show and shadow finer relief than the probes resolve.

Set [[Prism.TerrainTessellationOptions.maxPatches]] to allocate a bounded near-field pool.
Its geometry counts toward the renderer's mesh budget. Patch generation uses one asynchronous
submission at a time and publishes completed geometry between frames. If a patch is still
building, the current tile stays drawable. Devices without compute and storage buffers use
the regular terrain cut. The same region files and tiled range reads are used with either path.

With two subdivisions, set [[Prism.TerrainTessellationOptions.reliefPixelThreshold]] to vary
the factor between two and four using the projected height of the configured relief. Patches
with greater projected relief and steeper tiles get priority. When the factor changes, the
patch returns to the streamed surface before a replacement blends in. Buffers awaiting GPU
retirement still count toward the patch limit and the mesh budget. The latest update reports
those bytes in [[Prism.TerrainStreamingStats.refinedBytes]].

Set [[Prism.TerrainTessellationOptions.materialHeight]] to drive the relief with the red height
channel of the layers' metallic-roughness textures. The shader blends these heights with the
paint and height weights, uses the material projection, and filters at the spacing of the
generated vertices. Each patch keeps that sampled field through its morph. The bound in
[[Prism.TerrainTessellationOptions.relief]] still applies. The stored field counts against the
geometry budget.

## Anchor ground cover to relief

Cook cell-local placements with [[Prism.TerrainRegion.scatterSurface]]. Set
[[Prism.TerrainTessellationOptions.scatterAnchors]] when the ground cover should follow
near-field relief, then call [[Prism.TerrainStreaming.alignScatterCell]] after each cut
update and before visibility or rendering changes. Align both the detailed and impostor
cells during a handoff. Smaller scatter cells can share the finest terrain grid when
their size divides the terrain tile width.

Each placement keeps its authored height and receives the published relief interpolated at its
horizontal anchor. Blends reuse the last sampled height grid, with a new readback when the
relief is generated or a height mip arrives. When a patch disappears, the placement returns to
its cooked height. [[Prism.TerrainStreaming.hasCoverage]] still controls acceptable error in a
coarser streamed tile.

Enable [[Prism.TerrainStreamingOptions.coarseScatterAnchors]] to follow the visible terrain
triangles at coarser levels, including after a coarse tile receives a refined patch. The
placement origin must be on the cooked terrain. The streamer keeps a CPU height lattice for
each resident terrain tile, with one float per base vertex outside the skirts. Placements
follow the published geomorph. For a dithered transition, they interpolate between the two
surfaces using the same transition progress.

## Rasterize fine terrain triangles

On a device with compute and 64-bit buffer atomics, set
[[Prism.RenderSettings.visibilityBuffer]] and [[Prism.RenderSettings.softwareRaster]] with
one sample per pixel to send eligible terrain triangles through Prism's software visibility
rasterizer. Both the streamed tile and its GPU-generated patch supply indexed geometry to
the pass. Prism rasterizes small triangle groups in compute and sends larger or clipped
triangles to the hardware visibility pass. Both paths use the same material resolve. A
fog-only view can use this separate visibility pass alongside the fog's depth input.
Views that use the combined screen-space material and visibility buffer rasterize
through the graphics pipeline.

This choice affects camera visibility. Terrain shadows use the current tile mesh and traced
lighting uses its resident proxy. [[Prism.Renderer.setVisibilityRasterCounting]] can count
the compute work of the terrain's material separately from other draws.

## Advance the cut between frames

Open a [[Prism.TerrainRegion]] on a loading thread. Opening reads the index. Keep the region file
available while the renderer holds its catalog. Mount the prepared index on the renderer thread.
Use a [[Prism.Renderer]] created with `streamOnUpload` disabled and a matching [[Prism.RenderWorld]].

```swag
var terrain = try Prism.TerrainStreaming.create(ref renderer, ref world, {0, 0}, 64, 6, {geomorphSeconds: 0.16})
var prepared = try Prism.TerrainRegion.open("valley.terrain", 64)
try terrain.mount(ref prepared)

// Between successive frame submissions. Use the actual viewport size in pixels.
let budget = try terrain.updateView(camera, viewportHeight, elapsedSeconds, viewportWidth: viewportWidth)
try renderer.render(ref world, camera, target, {})
```

Use [[Prism.TerrainStreaming.mountStep]] to distribute index insertion across frames. Call
[[Prism.TerrainStreaming.reserveTiles]] during loading to allocate catalog capacity ahead of time.
The residency and request limits in [[Prism.TerrainStreamingOptions]] cover visible tiles, pending
loads and retained parent tiles. Set the render device's byte budgets for geometry and textures as
for other world cells. When a region leaves the coarse window, Prism releases its requests and the
assets no other cells use. The region index stays mounted so it can be revisited.
Regular terrain trees derive child indices, tile origins and placements from the shared grid.
A contiguous region needs one mesh-base index alongside its geometric errors. Interleaved mounts
retain one mesh index per tile.

For a bounded route, mount the initial working set and call [[Prism.TerrainStreaming.sealCatalog]]
to stop additional terrain slots from being registered. Open upcoming terrain files
on a loading thread. After the camera leaves a mounted region, pass its origin and an opened
replacement to [[Prism.TerrainStreaming.replaceRegion]] between frames. Keep the current cut
drawable while a slot retires. A successful replacement reuses the catalog slots. This keeps
unrelated mesh IDs stable and bounds the catalog by the number of initially mounted regions.
Reopen an evicted region when visiting it again.

The cook measures each tile's elevation error against its descendants, including displacement.
The controller estimates that error in pixels using the projection, viewport and distance to the
tile's bounds. A nearby range keeps finer paint samples even on flat ground. Tune the threshold
with [[Prism.TerrainStreamingOptions.pixelError]]. The coarsening threshold is lower to keep a
stable choice while the camera hovers near a boundary. The cut gives the tiles near the eye first
claim on the budget, then ranks candidates by projected error across the mounted regions.
When both viewport dimensions are supplied, the view and a margin around it receive priority
while offscreen tiles remain eligible.
Existing packs without error data still
open and use cell distance. Recook them to use camera-dependent selection.

Prism keeps a parent visible until a complete group of children is drawable and its traced proxies
are available. To blend their geometry, set [[Prism.TerrainStreamingOptions.geomorphSeconds]]
on a Swag compute device. The four children take over on the parent's triangulated surface,
using the parent's normals and paint at their sample positions. They then move together to
their cooked surface. Coarsening follows the same path in reverse. An ongoing transition can
change direction. Use zero to keep the earlier cut policy.

The camera, depth pass and directional shadows draw the same interpolated buffers. Cooked skirts
cover edges between groups at different levels. The original tile data and its traced proxies
stay resident through the transition. Traced GI uses the baked proxies of the visible cut and
continues to update as the camera moves. The temporary vertex and paint buffers count against
the renderer's geometry budget. When they cannot fit, that group keeps its current coverage and
retries in a later update. The near-field tessellation blend runs once a tile has settled on
its cooked surface.

For cell-distance selection, call [[Prism.TerrainStreaming.update]] with the camera's absolute
finest cell. This method also supports an optional screen-space transition through
[[Prism.TerrainStreamingOptions.transitionSeconds]]. With very large world coordinates, store
camera positions in double precision or as absolute cells plus a local offset. Use
[[Prism.TerrainStreaming.setGridOrigin]] when the render origin changes, and transform the camera,
lights and other render objects into that same local coordinate system.

To put the camera close to the ground in a large scene, set [[Prism.OrbitCamera.nearClip]]
independently of [[Prism.OrbitCamera.sceneRadius]]. Keep the near distance above zero to preserve
depth precision, and keep it in front of the nearest ground the viewer should see.

## Stream vegetation and stones on the terrain

Before mounting a prepared region, read a cell with [[Prism.TerrainRegion.scatterSurface]]. It
decodes the finest cooked surface for that cell, including its displacement and paint. The
receivers use the same local origin and diagonal as the streamed tile. A paint mask can select
the materials where a species or stone type is allowed. Pass the receivers to
[[Prism.Scatter.cellPlacements]] and store the resulting placements with the scatter cell.

Keep the scatter and terrain controllers on the same renderer and world. Use
[[Prism.TerrainStreaming.setScatterOrigin]] when the render origin changes, and use
[[Prism.TerrainStreaming.hasCoverage]] after the terrain update to decide which scatter cells to
show. A coarser tile is suitable for a placement whose allowed vertical error exceeds that
tile's recorded geometric error. During a geomorph, a finite error tolerance tests the blend
of the cooked bounds for both levels. A request without an error tolerance waits for the fine
endpoint before accepting that level. Request file-backed prototypes ahead of the view and
keep a previous representation visible until the incoming cell is ready.
