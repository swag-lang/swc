# Scatter meshes over a surface

Use [[Prism.Scatter.place]] to populate a scene with many placements of a few shared meshes.
Trees, grass, rocks and props can use the same receiver and palette. Each used prototype adds
one scene node. Its instances refer to the unchanged mesh and its materials. The renderer uses
its existing instance hierarchy, occlusion tests, indirect draws and streamed mesh levels where
those paths are enabled.

```swag
let receiver = try Prism.Scatter.trianglesOf(ref scene.meshes[groundMesh])
let palette: [2] Prism.Scatter.Prototype = [
    {mesh: treeMesh, minScale: 0.8, maxScale: 1.4},
    {mesh: rockMesh, weight: 3, minScale: 0.4, maxScale: 1.2, alignToNormal: true}]
let count = try Prism.Scatter.place(ref scene, receiver.toSlice(), palette,
                                  {density: 0.12, seed: 771, minUpDot: 0.6})
```

Orient the receiver triangles toward the side that receives objects. Use their density values
as a mask for paths, buildings, water or other clearings. Use separate layers when trees, shrubs
and ground cover need different density and slope rules. The layer budget reduces density
throughout the region. Sampling allocates placements in proportion to surface area and uses a
shifted [R2 sequence](https://extremelearning.com.au/unreasonable-effectiveness-of-quasirandom-sequences/)
inside each face. This reduces clumps relative to independent uniform samples on large faces.
The mask is per face and placements can overlap. Author additional clearance where required.

Use a file-backed palette with [[Prism.ImportOptions.deferMeshBuffers]] for dense geometry. Prism
can cook static opaque and alpha-masked prototypes into cluster pages, select their level of detail
and rasterize small triangles through its visibility path on capable devices. The triangle arrays
required by [[Prism.Scatter.trianglesOf]] belong to the receiver mesh. A deferred prototype remains
referenced by mesh index and is loaded by the renderer as usual. Author a useful pivot on every
prototype because placements put the mesh origin on the receiving surface.

For bounded residency, work one cell at a time. Generate the list with [[Prism.Scatter.cellPlacements]]
from cell-local triangles and use a stable seed for each cell and layer. During cooking, pass the
lists as [[Prism.WorldPack.Cell]] values to [[Prism.WorldPack.write]]. The GLB catalog, its geometry
and its textures stay shared. Each placement list is an independently indexed resource.
For a large offline cook, pass each completed cell to [[Prism.WorldPackWriter.add]] and release
its placements before preparing the next one. [[Prism.WorldPackWriter.publish]] installs the
completed pack after all cells have been added.

```swag
// Loading thread, after mounting the pack and obtaining its first mesh index.
var placements = try pack.loadCell(coordinate, mount.firstMesh)
// Render thread, between frames.
try streaming.prefetchCell(coordinate, #move placements)
```

Call [[Prism.WorldStreaming.setVisible]] when the cell is ready and [[Prism.WorldStreaming.remove]]
after it leaves the retained set. The last user releases a shared resource. Engines that generate
placements during play can pass the cooked list directly to the same prefetch operation. Keep disk
reads and placement preparation off the interactive frame path. The compute version writes bounded
batches and reads the samples back when cooking the cell. The renderer uses the same placements
across later frames. `prism.scene.stats` reports the number of authored mesh placements in a scene.

Pass a device to sample with its compute shader. [[Prism.Scatter.Profile]] records the dispatch count and
sampling time when the device reports timestamps. The render-benchmark workspace measures placement,
world extraction and frame time on the same inputs.

## Space a layer across cell boundaries

Use [[Prism.Scatter.cookCell]] when the same layer must respect clearance across grid cells.
Give each species an [[Prism.Scatter.Prototype.exclusionRadius]] in world units at scale one.
Two candidates conflict when their horizontal distance is less than the sum of their scaled radii.
Cook independent layers when they can overlap, such as a canopy and the ground cover beneath it.

The [[Prism.Scatter.CellReceiver]] supplies terrain for the requested cell and nearby cells.
It returns local triangles and returns an empty slice outside the authored map. Use the same
seed and palette for all cells of a layer. An optional [[Prism.Scatter.HabitatMask]] samples
moisture, canopy or paint at each candidate and returns a survival probability for its species.
Changing a patch of the mask can affect spacing within the largest pair distance. The cell's
output cap is applied after masking and spacing.

```swag
let trees: [1] Prism.Scatter.Prototype = [{mesh: treeMesh, minScale: 0.8, maxScale: 1.4,
                                         exclusionRadius: 0.55}]
let cooked = try Prism.Scatter.cookCell(ref scene, coordinate, receiverOfCell, trees,
                                        {cellSize: 24, layer: {density: 0.12, seed: 771},
                                         habitat: treeHabitat})
try streaming.prefetchCell(coordinate, #move cooked.placements)
```
