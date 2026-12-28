# Stream world cells

Build a shared scene catalog with [[Prism.ImportOptions.deferMeshBuffers]] and
[[Prism.ImportOptions.deferImageFiles]] for file-backed assets. A catalog can contain meshes
used by many cells. Supply the placement transforms when the cell enters range. Keep the
source files available while those meshes and images can be requested.

Create the renderer with [[Prism.RendererOptions.streamOnUpload]] disabled. Upload the catalog
once, extract its world, and keep a [[Prism.WorldStreaming]] controller for that pair. The
controller keeps the file-backed geometry and images referenced by the engine's active or
prefetched cells. Images used by several cell materials share residency. An image without data
reads a shared neutral texel while its first levels arrive.

```swag
var renderer = try Prism.Renderer.create(device, {streamOnUpload: false})
try renderer.upload(ref catalog)
var world: Prism.RenderWorld
world.extract(ref catalog)
var cells = try Prism.WorldStreaming.create(ref renderer, ref world)

let placements: [1] Prism.StreamCellPlacement = [{0, Core.Math.Matrix4x4.createIdentity()}]
try cells.prefetch(42, placements)

// Repeat this block on the render thread as the engine advances frames.
if cells.isReady(42)
{
    cells.setVisible(42, true)
}

try renderer.render(ref world, camera, target, {})
```

Choose prefetch candidates from the engine's spatial index. Call
[[Prism.WorldStreaming.setVisible]] to place the instances or retain a hidden cell's resources
for a likely return. Call [[Prism.WorldStreaming.remove]] for cells outside the retained range
or made obsolete by a teleport. Removal cancels outstanding reads and returns the cell's
unshared textures, geometry and traced proxies to the renderer. The device reclaims allocations
once queued frames have finished using them.

Track the active set and resident bytes with [[Prism.Renderer.imageStreamingStats]] and
[[Prism.Renderer.meshStreamingStats]]. The memory budgets account for logical residency and
admit finer levels after reserving the active texture tails and coarsest geometry and proxies.
Size the retained cell set so that its coarse data fits, including overlap during transitions.
On Vulkan, [[Prism.VulkanDeviceStats.retiringBytes]] reports the bytes still held by released
resources that are awaiting GPU completion.

A deferred glTF mesh with uncompressed static triangles can use temporary coarse
geometry when the cooking budget cannot hold either complete cook. The cache keeps
the full result's key available for a later load. Check
[[Prism.Cook.CacheStats.meshCookLimited]] to count these fallbacks.

## Predict a corridor on a large grid

For a regular terrain grid, keep absolute cell coordinates separate from local render
transforms. Choose a cell size in meters and floor the X and Z positions divided by that
size. Apply the same conversion to the position predicted from velocity and the expected
loading time. Use double precision or integer world coordinates before this conversion.

[[Prism.WorldCell.plan]] lists nearby cells first and extends the square along the predicted
path. For a radius of one, each straight step adds three cells and each diagonal step adds
five. Work depends on the radius and the step limit even if the destination is far away.
Reuse the array and recompute when the current or predicted cell changes.

```swag
var wanted: Core.Array!{Prism.WorldCell}
let current = Prism.WorldCell{-2, 1}
try cells.setGridOrigin(current, 128)
let nearby = current.plan({2, 1}, ref wanted, radius: 1, ahead: 3)
for cell, index in wanted
{
    let id = cell.id()
    if not cells.contains(id)
    {
        // Look up this cell's placements in the engine's map before prefetching.
        try cells.prefetchCell(cell, placements)
    }

    cells.setVisible(id, index < nearby and cells.isReady(id))
}
```

The example reuses one placement list. In a game, store the placements for each occupied
cell, skip empty cells, and limit new requests per frame in list order. Recheck readiness
each frame. Compare the previous and current sets by [[Prism.WorldCell.id]] and call
[[Prism.WorldStreaming.remove]] for departed cells after any retention period. On a
teleport discard the old prediction and begin at the destination. Keep transforms local to their cell when using
[[Prism.WorldStreaming.prefetchCell]]. The example uses 128-meter cells. Choose an origin
near the player and keep it stable across ordinary cell crossings. When render coordinates
lose precision, call [[Prism.WorldStreaming.setGridOrigin]] between frames and move the
camera, lights and non-grid objects into the same coordinate system. A change waits for
in-flight frames and restarts temporal effects, so avoid shifting the origin every frame.

## Generate hierarchical levels of detail

Use [[Prism.Scene.buildHlod]] during asset preparation for one region at a time.
Group nearby static placements in a common local coordinate system. The builder reads
only the selected geometry ranges, simplifies each distinct source primitive once per
group, compacts its vertex attributes and batches placements by material and layout.
A ratio of 0.25 targets a quarter of the triangles. Borders and the error limit can
prevent the simplifier from reaching that target.

```swag
// Before renderer.upload, with the original meshes in catalog.
let group: [2] Prism.StreamCellPlacement = [
    {0, Core.Math.Matrix4x4.createIdentity()},
    {0, Core.Math.Matrix4x4.createTranslation({128, 0, 0})}]
var proxyMesh = try catalog.buildHlod(group, ratio: 0.25, maxError: 0.5)
let proxyIndex = cast(u32, catalog.meshes.count)
catalog.meshes.add(#move proxyMesh)
```

Place `proxyIndex` at the group's origin. To build the next level, supply the proxy
indices of adjacent regions with transforms relative to their common parent. Error
limits apply per simplification in the source mesh's units. Account for scale and
accumulated error when choosing each level. The output uses the original materials
and textures. By default generated meshes stay in memory. Use the disk option below
to stream regional geometry on demand. Keep animated objects separate.

### Generate a sparse hierarchy

For an existing grid, supply one [[Prism.HlodCell]] per occupied base cell, with
placements local to its lower X and Z boundaries. [[Prism.Scene.buildHlodLevel]]
groups adjacent nodes into aligned two-by-two blocks. It visits the supplied cells
and skips empty space. Build the next level from its result, keeping the base cell
size constant. Repeated blocks can share a proxy mesh within one call. Use a stable
order for children and placements so identical local transforms and mesh indices
match. Keep separate streaming IDs for the instances of a shared mesh.

Even with different layouts, one call reads and simplifies each source primitive
at most once. The builder groups transforms by source mesh. In-memory builds
decode one primitive at a time and retain the generated meshes of the entire
input region. Use smaller aligned regions or export to disk to limit peak
memory during generation.

```swag
// leaves is an Array!{Prism.HlodCell} from a regional spatial index.
let blocks = try catalog.buildHlodLevel(leaves.toSlice(), 128, ratio: 0.5)
let regions = try catalog.buildHlodLevel(blocks.toSlice(), 128, ratio: 0.5)
```

Each region's `children` index into `blocks`, whose children index into `leaves`.
Keep these arrays in their original order. Split offline jobs at boundaries aligned
to the largest block you build. For two levels, use multiples of four base cells.
A node at negative coordinates belongs to the block starting at the lower aligned
coordinate. For example, columns -2 and -1 share the parent starting at -2.

After upload, set the grid origin with the same base size. Use
[[Prism.WorldStreaming.prefetchHlod]] for the active nodes, assigning distinct
engine IDs even when a parent and child share their origin. Pass those IDs to
[[Prism.WorldStreaming.advanceDetail]]. Finish a region transition before refining
its children. Origin changes move all visible levels together.

### Share cooked assets with a team

Give each workstation its own local [[Prism.CookOptions.directory]] and point
[[Prism.CookOptions.shared]] to the same team directory. Use a mounted filesystem that supports
atomic rename within a directory, such as a NAS share or a cloud file share. The application
uses the operating system's credentials for the mount.

```swag
let cook = Prism.CookOptions{directory: "cache/prism", shared: "/mnt/team/prism-cache"}
let renderer = try Prism.Renderer.create(device, {cook: cook})
```

Prism checks the local cache first. On a shared hit it verifies the pack and, by default,
copies it into the local cache for subsequent loads. Recipes for file assets use the content
of their source ranges, so workstations can keep their assets in different local directories.
On a miss Prism cooks locally and publishes to the shared directory in the background. A pack
becomes visible at its final name only after the complete file has been renamed into place.
Local eviction and the free-space reserve apply to the local tier.

Use [[Prism.CookOptions.sharedAccess]] to configure a read-only or write-only client. Inspect
[[Prism.Cook.CacheStats.sharedHits]], [[Prism.Cook.CacheStats.sharedPublished]],
[[Prism.Cook.CacheStats.sharedWriteFailures]] and [[Prism.Cook.CacheStats.sharedWriteSkipped]]
through [[Prism.Renderer.cookStats]] to check that the share is serving results and accepting
publications. A slow or unreachable share can time out and Prism can cook locally. Once the
cache has seen a remote mount, it rejects reads and writes to the local directory exposed by
an unmount. [[Prism.CookOptions.sharedTimeout]] bounds waiting for a shared operation
to make progress. Processes exchange pack data through one reusable block of shared memory.

Set [[Prism.CookOptions.sharedCompression]] to `.Lz4` or `.Zstd` to compress new shared
packs. Each pack records its codec, so changing the writer setting keeps previous packs
readable. The default `.None` also lets older Prism clients read new publications.
Use clients that support indexed shared packs when publishing compressed results.
Prism reads existing compressed packs and uses a block offset table in new publications.
A pack can serve ranges on the share when no local copy fits. When copying, Prism checks
that it can admit the download and verifies it before publishing the local standard pack.
Local standard packs keep their direct streaming reads. The optional texture mip zero
has its own pack and can also stream from the share.

Native applications run shared cache operations and page reads in a separate process.
Closing the cache cancels reads and gives outstanding publications a short grace period. A local record tracks
each temporary publication, so opening the same cache or contacting the share again can remove
the unfinished file. An active publisher keeps ownership of its own temporary file.

### Reclaim space in a local cook cache

Enable [[Prism.CookOptions.adaptiveLocal]] to let Prism compact cold local packs when
space runs short. The option is off by default. A verified shared pack, or a pack
just published by this cache, can make its local copy a preferred eviction candidate.
The confirmation expires and is cleared when the tier times out.

Cold packs without a confirmed shared copy can be compacted one at a time into independent
Zstandard chunks. The compact file uses a separate path. Active pack readers hold a lease
while consuming their ranges. A conversion reserves CPU memory and enough free space for
the new file, and the original stays available until a replacement is published.
When the disk lacks staging space, eviction remains available for idle packs.

A lookup can use the compact pack directly by decoding the ranges it needs. It restores
the standard pack when there is enough room to finish the write and leave extra headroom.
The fixed quota leaves a separate margin for restoring a pack, so making a copy readable
does not immediately trigger another conversion. Check [[Prism.Cook.CacheStats.compactedBytes]],
[[Prism.Cook.CacheStats.sharedBackedEvicted]] and [[Prism.Cook.CacheStats.promoted]] in
`prism.view.cookStats` or [[Prism.Renderer.cookStats]] to observe this behavior.

### Cook HLOD blocks incrementally

[[Prism.Scene.buildHlod]] and [[Prism.Scene.buildHlodLevel]] use the Prism cook
cache by default. The `prism-hlod` cooker stores one standard asset pack per
distinct block. Pass the same [[Prism.CookOptions]] to the builder and renderer
to share their local and shared cache tiers. The local tier grows with available space on its
volume and leaves 256 MiB free by default. Change [[Prism.CookOptions.localFreeSpaceReserve]]
to set that margin, or set [[Prism.CookOptions.localBudget]] to add a fixed ceiling.

```swag
let options = Prism.CookOptions{directory: "cache", shared: "team-cache"}
var stats: Prism.Cook.CacheStats
let blocks = try catalog.buildHlodLevel(leaves.toSlice(), 128,
    cook: options, cookStats: ref stats)
```

The key includes the source geometry, material indices, local transforms,
simplification ratio, error bound and build identity. File inputs use the mesh
cook's content digests. Moving a source file or relocating a whole block without
changing its local geometry allows reuse. The builder reconstructs the grid and
child lists on every call, then simplifies only the sources of missing blocks.
Changing a texture alone does not change the proxy geometry.

The optional counters describe one call. Check `localHits`, `sharedHits`,
`misses` and `published` to measure reuse. Disabling mesh cooking bypasses the
cache. With `onDemand` disabled, a miss still builds the requested mesh but does
not publish it. A damaged entry is discarded and rebuilt.

Use `storagePath` for a standalone runtime export. It assembles the current
regional index and geometry from both reused and newly generated blocks.
Keep exports outside the cache directory. Cache eviction then leaves the game
files intact. The game can stream these files without access to the build cache.

### Stream generated HLOD geometry from disk

Write one file per region and level during asset preparation. Use new paths in
an existing directory. Publish a new revision under a different name so that
older readers can finish their requests.

```swag
let blocks = try catalog.buildHlodLevel(leaves.toSlice(), 128,
    storagePath: "north-blocks.hlod")
let regions = try catalog.buildHlodLevel(blocks.toSlice(), 128,
    storagePath: "north-regions.hlod")
```

The builder returns the parent nodes it grouped during generation. It records
the geometry ranges as it writes the file and attaches them to the catalog
after publication. You can build the next level without reopening the index.

During export, Prism reads geometry from current cache packs one block at a time.
As soon as a new block receives its last primitive, the builder publishes it
to the cook cache and releases its geometry if a local pack is available.
This trades a read per new block for lower peak memory on a cold export.

For disk exports, `maxIndexBytes` defaults to 64 MiB. Before cooking, Prism
checks that the index can hold the header, all parent nodes and at least one
primitive per distinct mesh. Nodes sharing a mesh share its primitive records.
Additional primitives can still exceed the limit, so Prism checks the complete
index before writing the file. Geometry is outside this budget.

During a disk build, Prism processes the placements of each group of
source primitives one block at a time. The `stagingBytes` target defaults to
8 MiB for decoded geometry, vertex remapping and bookkeeping. Before grouping
a deferred primitive, Prism keeps only the vertices used by the simplified
triangles, in first-use order. It releases the original indices and vertex
remap. The source files and resident meshes stay unchanged.

When the next source would exceed the target, Prism processes the oldest
sources first. Keeping some sources for the next group can reduce the amount
of unfinished geometry held across blocks. A primitive larger than the target
runs alone. Zero processes one primitive at a time.

If many blocks share the same set of meshes, try raising `stagingBytes` to
fit those sources together. This can reduce peak memory by finishing each
block before starting the next. Changing the target preserves cache keys.
Allow extra memory for the primitive being prepared, simplification, queued
transforms, the regional index and unfinished blocks that span several groups.

When a new block has no local pack, a multi-mesh export stages that block
in the same format as a cook payload. This also works with caching disabled
or with `onDemand: false` and does not publish the misses. A separate
buffer collects finished blocks until it reaches `stagingBytes` or 8 MiB,
whichever is smaller. Zero writes each block immediately.

Allow space for the last block added to the buffer and for one temporary file
beside the destination. That file can grow to the size of the uncompressed
blocks without local packs. Prism reads them in regional order and removes
the temporary file on success or failure. Multi-mesh exports also stage
older packs without a primitive count as each mesh is restored.

If a block disappears or fails verification during export, Prism checks the
remaining packs and discards the partial file. It retries through the cook
cache, keeping healthy blocks on disk and rebuilding missing geometry with
the same staging target. If another deferred read fails during this retry,
Prism makes one final attempt using the same staging target. It still reads
and publishes through the cook cache but stages every completed block, so
the regional writer no longer needs the packs to remain in the cache.
Allow temporary disk space for the entire uncompressed level in this case.

Each distinct mesh is stored once, with one contiguous range per primitive.
The file contains the grid nodes, child indices, bounds and static geometry.
Preserve the material and texture catalog separately, with the original material
indices.

In a later session, open the required regional indexes on a loading thread before
uploading the scene. [[Prism.Scene.loadHlodLevel]] assigns new mesh indices relative
to the receiving scene. The file uses the original base cell size at every level.

```swag
let regions = try scene.loadHlodLevel("north-regions.hlod", 128)
let blocks = try scene.loadHlodLevel("north-blocks.hlod", 128)
var renderer = try Prism.Renderer.create(gpu, {streamOnUpload: false})
try renderer.upload(ref scene)
var world: Prism.RenderWorld
world.extract(ref scene)
var cells = try Prism.WorldStreaming.create(ref renderer, ref world)
try cells.setGridOrigin(regions[0].origin, 128)
try cells.prefetchHlod(100, ref regions[0])
```

Keep the scene, renderer and world alive while streaming. Render frames to advance
requests and use [[Prism.WorldStreaming.isReady]] before showing a node. Use
[[Prism.WorldStreaming.remove]] to release its request. The last user releases a
shared mesh. Indexes and mesh descriptors remain in memory. Geometry uses the
renderer's existing streaming and cache budgets. Keep the files available until
the renderer is finished. The index checksum is checked on open and each primitive
checksum on decode.

### Add a region during play

For a map whose indexes would take too long to open at startup, prepare each
region on a loading thread with [[Prism.HlodRegion.open]]. Transfer the result
to the renderer thread and call [[Prism.WorldStreaming.mountHlod]] between
frames. The original scene must already contain the materials in their original
order. Set the grid cell size before mounting.

```swag
// Loading thread
var prepared = try Prism.HlodRegion.open("south.hlod", 128)

// Renderer thread, after transferring ownership of prepared
let south = try cells.mountHlod(ref prepared)
try cells.prefetchHlod(200, ref south[0])
```

Mount once per regional file and keep the returned nodes for later visits.
A successful mount consumes the prepared region. A failed mount leaves it available
for retry. Existing mesh indices and instance handles remain valid. Mounting adds
descriptors to the renderer catalog for its lifetime. Release requests as the
player moves away to free geometry and textures no longer in use.

### Spread a regional mount over several frames

Use [[Prism.WorldStreaming.mountHlodStep]] once per frame on the renderer thread.
Keep the prepared region alive on the same controller. An empty result means the
mount is pending. Continue rendering the previous detail until the returned nodes
have been prefetched and are ready.

```swag
// During loading, allow for the additional regions expected during play.
try cells.reserveHlod(12000, 60000)

// Between frames, after receiving prepared from the loading thread.
let budget = Prism.HlodMountBudget{maxPrimitives: 256, maxNodes: 512, maxMicroseconds: 1000}
if prepared.remainingNodes()
{
    let ready = try cells.mountHlodStep(ref prepared, budget)
    if not ready.isEmpty()
    {
        try cells.prefetchHlod(200, ref ready[0])
        // Keep the completed nodes for later visits.
    }
}
```

The example shows the defaults. Each call registers whole meshes, then resolves
node placements. A mesh larger than the primitive quota advances alone. Both
count limits must be positive. Set `maxMicroseconds` to zero for count limits
alone. Time is checked between batches, so an allocation or a large mesh can
exceed the target. For a shared frame budget, advance one region per frame in
priority order. Switching regions between calls preserves the assigned indices.

[[Prism.WorldStreaming.reserveHlod]] moves potential table growth into loading.
Use additional mesh and primitive counts across all planned mounts. Tools can
run `prism.worldStreaming.reserveHlod meshes: 12000 primitives: 60000` on a
registered controller. Without sufficient headroom, a step may grow the tables
and move existing entries. Reservation leaves geometry on disk.

Use [[Prism.HlodRegion.remainingMeshes]], [[Prism.HlodRegion.remainingPrimitives]]
and [[Prism.HlodRegion.remainingNodes]] to track progress. A rejected step leaves
the previous progress intact. To pause, retain the region. Discarding it leaves
already registered descriptors in the catalog until the next upload.

## Switch a distant proxy and its children together

Give a distant region one proxy cell with a simplified mesh covering the same area as
its children. Supply the proxy geometry and the child IDs from the engine's spatial
index. Reserve distinct IDs for each level of the hierarchy.

Show the proxy as soon as it is ready. Prefetch the children while approaching and
call [[Prism.WorldStreaming.trySetDetail]] between frames. A pending or missing child
leaves the proxy visible. The reverse switch keeps the children visible until the
proxy is ready. List the entire group on each call, including children whose requests
were cancelled. Let this operation control visibility for the group.

```swag
let proxy = 100_u64
let children: [4] u64 = [101, 102, 103, 104]
// The engine has registered the proxy and started prefetching the children.
if cells.trySetDetail(proxy, children, true)
{
    // Keep the proxy requested for a quick return, or release it under pressure.
    cells.remove(proxy)
}
```

If the proxy was released, prefetch it again before switching back. Retain the
current selection between two distance thresholds to avoid repeated changes near
a boundary. For example, request detail below 200 meters and return to the proxy
above 250 meters. Budget for both representations during the handoff. Use the instant
switch for teleports. For continuous travel, call [[Prism.WorldStreaming.advanceDetail]]
once per frame before rendering any views.

```swag
// Keep wantDetail unchanged inside the hysteresis band.
let settled = cells.advanceDetail(proxy, children, wantDetail, deltaSeconds)
```

The default transition takes 0.25 seconds. Reversing direction retraces the current
fade. Keep the child IDs in the same order and avoid simultaneous transitions that
share a cell. A false result can indicate a pending request or an unfinished fade.
Removing a participant restores full visibility on the other side.

The camera uses complementary screen-space masks. Match proxy silhouettes and
region boundaries to avoid exposing gaps where only one mesh covers a pixel.
Use opaque static geometry. Shadow maps do not crossfade. During the transition
both sides use individual draws, so limit concurrent fades to nearby regions.

## Prioritize the cameras in the next frame

[[Prism.Renderer.render]] and [[Prism.Renderer.renderViews]] measure the camera draws that
survive frustum culling before choosing uploads. Meshes that are still loading contribute
through their bounds, so their geometry and textures can advance together. Each output
contributes its estimated screen coverage weighted by its pixel area. The greatest
magnification across views drives texture detail and the greatest projected mesh error
drives geometry detail. Submit cameras that share a budget in one call to
[[Prism.Renderer.renderViews]].

The upload scheduler ranks ready geometry and textures together. Visible coarse geometry,
whole images and texture tails precede optional detail. Coverage and projected error or
magnification rank requests within those groups. Each asset type still has its own upload
and residency budget. If Vulkan refuses visible base data, the next plan makes optional detail
evictable to free space for the retry. [[Prism.Renderer.setMeshPriority]] and
[[Prism.Renderer.setImagePriority]] can adjust asset urgency. The engine can remove cells
made obsolete by a teleport to release their pending reads and residency.

On Vulkan, each view reduces opaque depth into tiles and reads back the nearest and farthest
depths asynchronously. Prism projects boxes into the camera that captured the depth. During
translation, it checks extra tiles around the box and falls back to frustum demand if a nearby
surface might shift by more than that margin.

The same feedback nominates camera draws for occlusion rejection. Prism omits a draw only if
a retained opaque triangle or convex triangle pair in the current camera covers the draw's
projected bounds at a nearer depth. This check uses the current transforms and raster
projection, so a moving occluder can reveal the object in the same frame. The camera's depth
and shading passes both skip confirmed draws. Shadow, transparent and picking passes keep
their own draw lists.

A step exceeding a quarter of the smaller orbit distance or a turn exceeding 15 degrees
invalidates the view's earlier captures, including readbacks still pending. The engine can
also call [[Prism.Renderer.resetView]] for a known cut. A changed lens, resolution, or instance
set invalidates previous feedback. Missing results and multisampling without a single-sample
G-buffer use the frustum estimate.

Previously submitted reads can finish after a priority change. The exact mip levels sampled
by shaders are outside the current estimate. Shadow meshes and levels still used by a fade
carry demand from the preceding draw.

## Mount packs while the world is running

Use [[Prism.WorldPack.write]] during asset preparation to wrap a self-contained GLB in a
chunked pack. Use static primitives with file-backed geometry and embedded images that can be
deferred. Call [[Prism.WorldPack.open]] on a loading thread. It reads the pack index and the
GLB metadata by range. The static vertices, indices and image bytes remain in the pack.

Pass the opened pack to [[Prism.WorldStreaming.mountPack]] between frames. The returned
[[Prism.WorldPackMount.firstMesh]] is the base to add to that pack's mesh indices when
building cell placements. Previous mounts, cells and instance handles keep their indices.
The controller can prefetch the new cell while another cell is visible, or remove the old one
first when the overlap would exceed the available memory. Dropping the opened metadata after
mounting is safe. Keep the pack file available until the renderer releases the catalog.

A pack can also store its placement lists as [[Prism.WorldPack.Cell]] values. Load just the
wanted list with [[Prism.WorldPack.loadCell]] on a loading thread. Pass the mount's first mesh
index and hand the returned list to [[Prism.WorldStreaming.prefetchCell]] on the render thread.
For movement through a pack, open a [[Prism.WorldPackCellReader]] with the pack and mount's first
mesh. Queue the visible and lookahead cells with priorities, pump completions between frames,
and take the placements to prefetch. Cancel requests that leave the lookahead window. The
reader shares the same file source across cells and validates placements on its decode workers.
Keep the pack and reader in place while the reads are active. A proxy and its detailed geometry
can be registered at the same coordinate under distinct cell IDs and switched when ready with
[[Prism.WorldStreaming.trySetDetail]].
Use [[Prism.Scatter.cellPlacements]] to cook those lists from surface triangles. Multiple lists
can reference the same catalog mesh, texture or hierarchical proxy. When mesh cooking is enabled,
Prism can cook eligible dense catalog primitives into paged geometry from their packed GLB ranges.

## Set a physical device memory ceiling

Set [[Prism.VulkanDeviceOptions.memoryBudget]] when opening the device. It caps the sum of
Vulkan device memory commitments, including allocator blocks, upload staging, replacement
allocations and memory that remains held by GPU work after a cell leaves. Use
[[Prism.VulkanDeviceOptions.renderMemoryReserve]] to leave space for frame targets, render
graph transients and other allocations outside streaming uploads.

A streaming delivery refused by the ceiling stays queued and can retry when a later frame
collects retired allocations. Pixels and geometry become visible once their uploads complete.
Inspect [[Prism.VulkanDeviceStats.peakAllocatedBytes]] and
[[Prism.VulkanDeviceStats.budgetDenials]] to tune the retained set and the overlap between
cells. Leave enough memory for the frame itself and for the largest required upload. A device
allocation outside streaming reports [[Prism.GpuMemoryBudgetError]] when it cannot fit.

Tools can mount pack files and read Vulkan memory statistics through
[[Prism.WorldStreaming.registerCommands]] on the renderer's thread.
