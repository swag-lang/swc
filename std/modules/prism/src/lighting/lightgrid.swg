#global public

using Core, Core.Math

// The camera a [[Prism.LightGrid]] is built for.
//
// The grid divides the view frustum of `projection` into clusters: tiles of the
// `width` by `height` pixel viewport, by slices of view depth spaced logarithmically from
// `nearPlane` to `farPlane`.
struct LightView
{
    public
    {
        view:       Matrix4x4     // World to camera space, for row vectors; the camera looks along -Z.
        projection: Matrix4x4     // Perspective or orthographic projection, including any lens shift.
        nearPlane:  f32 = 0.1     // Distance of the near clip plane, positive.
        farPlane:   f32 = 100     // Distance of the far clip plane, beyond `nearPlane`.
        width:      u32 = 1       // Viewport width in pixels.
        height:     u32 = 1       // Viewport height in pixels.
        exposure:   f32 = 1       // Exposure scale of the frame, which sets how far a light counts.
    }
}

// Push constants of a pipeline that reads the light data, as [[Prism.LightGrid.bind]] pushes them.
internal struct LightConstants
{
    lightData:   u32     // Index of the light data in the buffer table.
    probeVolume: u32     // Index of the constants of the probe volume, zero when shading does not read it.
    probeData:   u32     // Index of the data of its probes.
    unused:      u32
}

#assert(#sizeof(LightConstants) == LightGrid.PushConstantBytes)

// The bound of one local light in view space, with the slices it touches.
//
// Coordinates are view-space X and Y, then the depth in front of the camera. A one-sided area
// light lights only the front of its plane, which cuts the sphere.
internal struct LightBound
{
    center:     Vector3     // Center of the sphere the light reaches.
    radius:     f32
    plane:      Vector4     // Normal toward the lit side and offset of the plane; zero for none.
    firstSlice: u32
    lastSlice:  u32
    visible:    bool     // Whether the sphere overlaps the depth span used to plan shadows.
    onScreen:   bool     // Whether its range can overlap a screen tile.
    rangeBound: bool     // The sphere encloses the full authored range, including the zero falloff.
}

// The projection and exposure used to decide which local lights can shade a view.
internal struct LightViewport
{
    view:         LightView
    tanX:         f32      // Half width at depth one, at every depth for orthographic views.
    tanY:         f32      // Half height at depth one, at every depth for orthographic views.
    orthographic: bool
    shift:        Vector2  // Offset added to clip XY before projecting the tile bounds back into the view.
    cutoff:       f32      // Illuminance below which a light is ignored, before exposure.
}

internal impl LightViewport
{
    func from(view: LightView, world: *const RenderWorld)->LightViewport
    {
        // Each unbounded source gets an equal share of the exposed error budget, anywhere in the
        // view. Counting before culling makes this independent of camera or cluster membership.
        var unbounded = 0_u64
        for ref light in world.lights.records where light.live and light.kind != .Directional and light.range == 0
        {
            unbounded += 1
        }

        let cutoff = LightGrid.ExposedCutoff / Math.max(view.exposure, 1e-30) / cast(f32, Math.max(unbounded, 1))
        return {view: view,
                tanX: 1 / Math.max(Math.abs(view.projection.m[0, 0]), 1e-6),
                tanY: 1 / Math.max(Math.abs(view.projection.m[1, 1]), 1e-6),
                orthographic: view.projection.m[2, 3] == 0,
                shift: projectionShift(view.projection),
                cutoff: cutoff}
    }

    // Returns how many times wider the view is at `depth` than at depth one.
    #[Swag.Inline]
    mtd const spread(depth: f32)->f32 => .orthographic ? 1 : depth

    // Returns the two enclosing axis intervals of a slice, in the space of the view.
    mtd const slabAxes(near, far: f32)->struct {x, y: Vector2}
    {
        let first = .spread(near)
        let last  = .spread(far)
        return {axisBounds(-1, 1, .tanX, .shift.x, first, last),
                axisBounds(-1, 1, .tanY, .shift.y, first, last)}
    }

    // Returns the view-space sphere around what `light` reaches, the plane that cuts it for a
    // one-sided light, and whether it can reach the viewport.
    mtd const boundOf(light: RenderLight)->LightBound
    {
        var result: #returntype
        let reach  = light.reach(.cutoff)
        var center = light.position
        result.radius     = reach
        result.rangeBound = light.range > 0
        if light.kind == .Spot and light.extentX == 0
        {
            // The smallest sphere around a cone of slant `reach` and half angle `angle`: around
            // its base disc for a wide cone, through its apex and base rim for a narrow one.
            let cosAngle = Math.clamp(-light.spotOffset / light.spotScale, -1, 1)
            if cosAngle > 0
            {
                let sinAngle = Math.sqrt(1 - cosAngle * cosAngle)
                if cosAngle < Math.ConstF32.Sqrt2 / 2
                {
                    center        = light.position + light.direction * (reach * cosAngle)
                    result.radius = reach * sinAngle
                }
                else
                {
                    let half = reach / (2 * cosAngle)
                    center        = light.position + light.direction * half
                    result.radius = half
                }
            }
        }

        let inView = .view.view.transformPoint(center)
        result.center = {inView.x, inView.y, -inView.z}

        // The plane of a one-sided light, through its surface, facing where it shines.
        if light.isOneSided()
        {
            let normal = .view.view.transformDirection(light.direction)
            let origin = .view.view.transformPoint(light.position)
            let facing = Vector3{normal.x, normal.y, -normal.z}
            let point  = Vector3{origin.x, origin.y, -origin.z}
            result.plane = {facing.x, facing.y, facing.z, -facing.dot(point)}
        }

        let nearest  = result.center.z - result.radius
        let farthest = result.center.z + result.radius
        result.visible = farthest > .view.nearPlane and nearest < .view.farPlane and result.radius > 0
        if not result.visible
        {
            return result
        }

        let end = Math.min(farthest, .view.farPlane)
        if .shift.x == 0 and .shift.y == 0
        {
            let spread = .spread(end)
            let xLimit = .tanX * spread * (1 + 1e-6)
            let yLimit = .tanY * spread * (1 + 1e-6)
            result.onScreen = Math.abs(result.center.x) - result.radius <= xLimit and
                              Math.abs(result.center.y) - result.radius <= yLimit
            return result
        }

        // The shifted slab can lie entirely to one side of the optical axis. Keep a margin
        // for the rounding of slice depths and of the per-slice divide.
        let slab    = .slabAxes(Math.max(nearest, .view.nearPlane), end)
        let padding = .spread(end) * 1e-6
        let xReach  = result.radius + .tanX * padding * (1 + Math.abs(.shift.x))
        let yReach  = result.radius + .tanY * padding * (1 + Math.abs(.shift.y))
        result.onScreen = result.center.x + xReach >= slab.x.x and
                          result.center.x - xReach <= slab.x.y and
                          result.center.y + yReach >= slab.y.x and
                          result.center.y - yReach <= slab.y.y
        return result
    }
}

// The extreme view coordinates occur on either depth face of the slab.
private func axisBounds(low, high, tangent, shift, near, far: f32)->Vector2
{
    let first = (low + shift) * tangent
    let last  = (high + shift) * tangent
    return {Math.min(first * near, first * far), Math.max(last * near, last * far)}
}

// What one slice job produces: the lights of each of its clusters, cluster after cluster.
internal struct LightSlice
{
    lights:  Array!{u32}         // Bound indices of the lights crossing the slice.
    rects:   Array!{u32}         // Per light of `lights`, its tiles: first and last column and row by bytes, or `LightGrid.NoTiles`.
    edges:   Array!{Vector2}     // View-space X bounds of each tile column, then Y bounds of each tile row, over the slice.
    near:    f32                 // View depth where the slice starts.
    far:     f32                 // View depth where it ends.
    shared:  bool                // Every tile of this slice has the same exact list.
    pairs:   Array!{u64}         // Cluster in the slice, high bits, and light, low bits, of every hit.
    counts:  Array!{u32}         // Hits per cluster of the slice, then their prefix sums.
    indices: Array!{u32}         // GPU light indices, cluster by cluster.
}

// One buffer of light data, in upload memory, mapped while it lives.
internal struct LightBuffer
{
    buffer:     BufferHandle
    descriptor: Descriptor
    words:      [..] u32 = []     // The mapped buffer.
}

// The buffers of light data of one frame slot: one per upload of the frame that last used it,
// since each view of a frame keeps its own lights.
internal struct LightSlot
{
    frame:   u64     // Frame whose uploads the buffers hold.
    used:    u32     // Buffers that frame took.
    buffers: Array!{LightBuffer}
}

// Assigns the lights of a [[Prism.RenderWorld]] to the clusters of a view, so that a shader
// evaluates at each pixel only the lights that reach it.
//
// The view frustum is cut into [[Prism.LightGrid.TilesX]] by [[Prism.LightGrid.TilesY]] screen
// tiles and [[Prism.LightGrid.Slices]] depth slices, spaced logarithmically so that clusters keep
// a similar shape from near to far. [[Prism.LightGrid.build]] bounds every local light by a
// sphere of the distance it reaches, from its shape and the cutoff illuminance, finds the slices
// it crosses, then, slice by slice, tests it against the box of each cluster in its screen
// rectangle; a one-sided rect or disk light also drops the clusters behind its plane. Each cluster
// ends with a range of a flat list of light indices. Directional lights reach every cluster and
// are listed apart, up to [[Prism.LightGrid.MaxDirectionalLights]].
//
// The build bounds chunks of lights in parallel, then fills independent depth slices in parallel
// and joins their lists in upload order. The result does not depend on the scheduling.
//
// [[Prism.LightGrid.upload]] writes a header, the lights, the shadow views, the cluster table and
// the index list into one storage buffer of the device, an array of texels of four 32-bit words
// that the shaders of `shaders/lights.swg` index. Each frame in flight has its own
// buffers in upload memory, so that a frame never writes what the GPU may still read. A renderer
// can leave the cluster table and the index list to compute passes that build the same lists on
// the GPU, from the bounds the CPU gives the lights; the CPU build stays as their fallback and
// their reference. The shadow atlas is a depth texture read through a comparison sampler, and
// through a plain one to find the casters of a soft shadow. Rect, disk, sphere and tube lights
// read the table of [[Prism.LtcTable]], which the grid uploads.
//
// The grid owns buffers, their descriptors, textures, samplers and pipelines of the device it
// uploads to; release them with [[Prism.LightGrid.release]] before the device goes.
#[Swag.NoCopy]
struct LightGrid
{
    using viewport: LightViewport
    tilesX:         u32 = TilesX
    tilesY:         u32 = TilesY

    // Lights in GPU order: every live light of the world, in slot order.
    gpuLights:   Array!{Shading.LightRecord}
    slotIndices: Array!{u32}             // GPU index of each world slot, or `Swag.U32.Max`.
    localLights: Array!{u32}             // GPU index of each local light, in bound order.
    locals:      Array!{RenderLight}     // Each light other than a directional one, in bound order.
    localIds:    Array!{u64}             // World slot and generation of each local light, in bound order.
    lightWorld:  u64                     // World lifetime that gives the light identities meaning.
    bounds:      Array!{LightBound}      // One per local light.
    directional: Array!{u32}             // GPU indices of the directional lights.
    slices:      Array!{LightSlice}
    clusters:    Array!{u32}     // Per cluster: first index and count.
    indices:     Array!{u32}     // Light indices of every cluster, in cluster order.
    shadowViews: Array!{Shading.ShadowView}
    header:      Shading.LightDataHeader

    // Records of the virtual shadow maps ([[VirtualShadowMaps.writeRecord]]), after the shadow
    // views, the texel of each directional light's record in them, `NoRecord` for none, and the
    // texels of the page tables that follow them, which the upload clears and the GPU writes.
    virtualWords:   Array!{u32}
    virtualRecords: [MaxDirectionalLights] u32 = [NoRecord, NoRecord, NoRecord, NoRecord]
    virtualTables:  u32
    parallelAt:     u64 = ParallelLights     // Local lights from which the build runs as jobs.

    // Cluster lists built on the GPU.
    clustersOnGpu:    bool                   // The last build left the cluster table and the index list to [[LightGrid.recordClusters]].
    indexCapacity:    u64                    // Most light indices the GPU lists of the last build can hold.
    sharedSlices:     u32                    // Bit per slice whose lights cover every tile.
    buildWords:       Array!{u32}            // Inputs of the GPU build, as `shaders/lightclusters.swg` reads them.
    buildFirst:       u64                    // Word of the uploaded light data where they start.
    clusterPipelines: [3] PipelineHandle     // The passes that count, place and list the lights of each cluster.

    // Device copy.
    slots:       Array!{LightSlot}     // Buffers of each frame slot.
    buffer:      BufferHandle          // Buffer of the last upload, read by the shaders.
    descriptor:  Descriptor            // Entry of `buffer` in the buffer table.
    emptyAtlas:  TextureHandle         // One texel at the far depth, bound when no atlas is given.
    compare:     SamplerHandle         // Comparison sampler of the shadow atlas.
    nearest:     SamplerHandle         // Plain sampler of the shadow atlas depths, for the soft shadow caster search.
    ltcTable:    TextureHandle         // The table of linearly transformed cosines of area lights.
    ltcSampler:  SamplerHandle         // Bilinear sampler of `ltcTable`.
    shadowAtlas: TextureHandle         // Atlas the shadow views point into, or none.
    atlasEntry:  u32                   // Texture table entry of `shadowAtlas`.
    entries:     [5] Descriptor        // Table entries of `emptyAtlas`, `ltcTable`, `compare`, `nearest` and `ltcSampler`.
}

impl LightGrid
{
    // Screen tiles across and down, and depth slices, of the cluster grid.
    const TilesX = 16_u32
    const TilesY = 9_u32
    const Slices = 24_u32

    // Refine after four local lights per coarse screen tile, keeping at least 16 pixels per tile.
    private const DenseLights        = TilesX * TilesY * 4
    private const MinTilePixels      = 16_u32
    private const MaxTileSubdivision = 4_u32

    // Directional lights a shader evaluates; further ones are ignored, dimmest first.
    const MaxDirectionalLights = 4_u32

    // A directional light without a virtual shadow record.
    const NoRecord = Swag.U32.Max

    // The total exposed illuminance that can be lost when unbounded lights are clipped. At 1/4096
    // of display white, the cut is far below an 8-bit step of the output.
    const ExposedCutoff = 1.0 / 4096.0

    // Local lights one bounding job handles, and the number of local lights from which the build
    // runs as parallel jobs. Measured on four cores with the city of the `lightgrid` stress test:
    // 512 lights take 155 us serial and 206 us as jobs, 2048 take 495 and 505 us, 10000 take
    // 2.6 and 1.7 ms. Below the threshold, starting jobs costs more than the work.
    const BoundChunk     = 2048_u64
    const ParallelLights = 2048_u64

    // Texels of the header that starts the light data.
    internal const HeaderTexels = cast(u32, #sizeof(Shading.LightDataHeader) / 16)

    // Bytes of the push constants [[Prism.LightGrid.bind]] pushes: the index of the light data,
    // padded to a texel.
    const PushConstantBytes = 16_u32

    // Texels of one light and of one shadow view in the light data.
    internal const LightTexels      = cast(u32, #sizeof(Shading.LightRecord) / 16)
    internal const ShadowViewTexels = cast(u32, #sizeof(Shading.ShadowView) / 16)

    // Words of one light bound among the inputs of the GPU build, and the tiles of a light that
    // misses the screen in a slice.
    internal const BoundWords = Shading.BoundWords
    internal const NoTiles    = Swag.U32.Max

    // Invocations of a work group of the passes that count and list the lights of each cluster.
    internal const ClusterGroup = 64_u32

    private const ClustersFile = #include("shaders/lightclusters.swg")

    mtd opDrop()
    {
        Swag.assert(not .buffer.isValid(), "release the light grid's buffer before dropping it")
    }

    // Builds the cluster lists of the lights of `world` seen from `view`.
    //
    // Replaces the shadow views of the previous build.
    mtd build(world: *const RenderWorld, view: LightView)->void => .buildWithSun(world, view, {})

    // With `onGpu`, the build stops at the screen rectangles of the lights in each slice, and the
    // passes of [[LightGrid.recordClusters]] list them on the GPU after the upload.
    internal mtd buildWithSun(world: *const RenderWorld, view: LightView, sun: RenderLight, refineTiles: bool = false, onGpu: bool = false)
    {
        .clustersOnGpu = false
        .indexCapacity = 0
        .sharedSlices  = 0
        .buildWords.clear()
        .viewport      = LightViewport.from(view, world)
        .shadowAtlas   = {}
        .gatherLights(world, sun)

        let grid       = me
        let boundCount = .bounds.count
        let runInJobs  = boundCount and boundCount >= .parallelAt
        if runInJobs
        {
            let chunks = (boundCount + BoundChunk - 1) / BoundChunk
            parallel for |grid, boundCount| chunk in chunks
            {
                grid.boundLights(chunk * BoundChunk, Math.min(boundCount, (chunk + 1) * BoundChunk))
            }
        }
        else
        {
            .boundLights(0, boundCount)
        }

        let subdivision = refineTiles ? .tileSubdivision() : 1
        .tilesX = TilesX * subdivision
        .tilesY = TilesY * subdivision
        let tileCount    = .tilesX * .tilesY
        let clusterCount = tileCount * Slices
        .clusters.resize(cast(u64, clusterCount) * 2)
        if .bounds.isEmpty()
        {
            // Directional lights live in the header. Cluster offsets and counts are already
            // zero when the previous build left the index list empty.
            if not .indices.isEmpty()
            {
                .clusters.fill(0)
                .indices.clear()
            }

            .fillHeader()
            return
        }

        if .slices.count != Slices
        {
            .slices.resize(Slices)
        }

        for ref slice in .slices
        {
            slice.counts.resize(tileCount)
        }

        .binSlices()
        if .shareFullView()
        {
            .fillHeader()
            return
        }

        if onGpu
        {
            if runInJobs
            {
                parallel for |grid| slice in Slices
                {
                    grid.clipSlice(cast(u32, slice))
                }
            }
            else
            {
                for slice in Slices
                {
                    .clipSlice(slice)
                }
            }

            // An empty index list keeps meaning an all-zero cluster table on the CPU.
            if not .indices.isEmpty()
            {
                .clusters.fill(0)
                .indices.clear()
            }

            .packClusterInputs()
            .clustersOnGpu = true
            .fillHeader()
            return
        }

        if runInJobs
        {
            parallel for |grid| slice in Slices
            {
                grid.fillSlice(cast(u32, slice))
            }
        }
        else
        {
            for slice in Slices
            {
                .fillSlice(slice)
            }
        }

        .joinSlices()
        .fillHeader()
    }

    // Returns the number of lights of the last build, directional lights included.
    mtd const lightCount()->u64 => .gpuLights.count

    // Returns the GPU indices of the lights of cluster (`x`, `y`, `slice`) in the last build that
    // listed them on the CPU.
    mtd const clusterLights(x, y, slice: u32)->[..] const u32
    {
        let cluster = x + y * .tilesX + slice * .tilesX * .tilesY
        let first   = .clusters[cluster * 2]
        return .indices.toSlice()[first until first + .clusters[cluster * 2 + 1]]
    }

    // Returns the GPU index of the light in slot `slot` of the world, or `Swag.U32.Max`.
    mtd const lightIndex(slot: u32)->u32 => slot < .slotIndices.count ? .slotIndices[slot] : Swag.U32.Max

    // Returns the position in `directional` of the brightest directional light of the last build,
    // the sum of its radiance channels, or `Swag.U32.Max` without a lit one.
    mtd const brightestDirectional()->u32
    {
        var result     = Swag.U32.Max
        var brightness = 0_f32
        for light, slot in .directional
        {
            let sum = Swag.vecReduceAdd(.gpuLights[light].intensity)
            if sum > brightness
            {
                result     = cast(u32, slot)
                brightness = sum
            }
        }

        return result
    }

    // Returns the cluster slice of a point `depth` in front of the camera, as the shaders find it.
    mtd const sliceOf(depth: f32)->u32 => .sliceOf(depth, Math.log(.view.farPlane / .view.nearPlane))

    // Writes the result of the last build into a buffer of `device` that frame slot `slot` owns,
    // growing it when it is too small, and makes it the buffer the following draws read.
    //
    // The GPU must be done with the frames that last used the slot, as after
    // [[Prism.FrameRing.begin]] returned it. Each upload of frame `frame` takes another buffer of
    // the slot, so that the draws of an earlier view of the frame keep reading their own lights.
    mtd upload(device: IDevice, slot: u32, frame: u64) fail
    {
        try .prepare(device)

        // Sections, each a whole number of texels: header, lights, shadow views, clusters, indices,
        // then the inputs of a GPU build.
        .fillSections()
        let clusterWord = cast(u64, .header.sections[2]) * 4
        let indexWord   = cast(u64, .header.sections[3]) * 4
        let maxWords    = Math.min(device.features().maxStorageBufferBytes / 4, cast(u64, Swag.U32.Max)) & ~3_u64
        if indexWord > maxWords
        {
            fail GpuMemoryBudgetError{"the fixed light data exceeds the storage buffer range"}
        }

        var indexWords = .clustersOnGpu ? .indexCapacity : .indices.count
        var words = indexWord + ((indexWords + 3) & ~3_u64) + .buildWords.count
        if words > maxWords
        {
            try .shareClusterLists(maxWords - indexWord)
            indexWords = .indices.count
            words      = indexWord + ((indexWords + 3) & ~3_u64)
        }

        .buildFirst = words - .buildWords.count

        .header.textures = [.shadowAtlas.isValid() ? .atlasEntry : .entries[0].index, .entries[1].index, .entries[2].index, .entries[3].index]
        let target = try .takeBuffer(device, slot, frame, words, maxWords)
        let cpu: [4] [..] const u32 = [
            Swag.makeSlice(cast([*] const u32, ref .header), cast(u64, HeaderTexels) * 4),
            Swag.makeSlice(cast([*] const u32, .gpuLights.toSlice().buffer), .gpuLights.count * LightTexels * 4),
            Swag.makeSlice(cast([*] const u32, .shadowViews.toSlice().buffer), .shadowViews.count * ShadowViewTexels * 4),
            .virtualWords.toSlice()]
        var start = 0_u64
        for part in cpu
        {
            Memory.copy(target.words.buffer + start, part.buffer, part.count * 4)
            start += part.count
        }

        // A frame that writes no page table reads no page.
        let tables = cast(u64, .virtualTables) * 4
        Memory.clear(target.words.buffer + start, tables * 4)
        start += tables

        if .clustersOnGpu
        {
            // The passes of recordClusters write the clusters and the indices.
            try device.flushBuffer(target.buffer, 0, start * 4)
            Memory.copy(target.words.buffer + .buildFirst, .buildWords.toSlice().buffer, .buildWords.count * 4)
            try device.flushBuffer(target.buffer, .buildFirst * 4, .buildWords.count * 4)
            return
        }

        Memory.copy(target.words.buffer + clusterWord, .clusters.toSlice().buffer, .clusters.count * 4)
        Memory.copy(target.words.buffer + indexWord, .indices.toSlice().buffer, .indices.count * 4)
        try device.flushBuffer(target.buffer, 0, words * 4)
    }

    // Creates on `device` what the grid binds besides its data: the samplers of the shadow atlas,
    // the atlas bound when there is none, and the table of linearly transformed cosines.
    // [[Prism.LightGrid.upload]] does it first when it was not done.
    mtd prepare(device: IDevice) fail
    {
        if .emptyAtlas.isValid()
        {
            return
        }

        let far: [1] f32 = [1]
        .emptyAtlas = try device.createTexture({width: 1, height: 1, format: .Depth32Float, mipmaps: false},
                                               Swag.makeSlice(cast([*] const u8, far.buffer), 4))
        .compare    = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None, compare: true})
        .nearest    = try device.createSampler({minFilter: .Nearest, magFilter: .Nearest, addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None})
        .ltcTable   = try LtcTable.createTexture(device)
        .ltcSampler = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None})
        .entries    = [try device.createTextureDescriptor(.emptyAtlas), try device.createTextureDescriptor(.ltcTable),
                       try device.createSamplerDescriptor(.compare), try device.createSamplerDescriptor(.nearest),
                       try device.createSamplerDescriptor(.ltcSampler)]
    }

    // Pushes the index of the uploaded grid's data to the following draws, and the buffer table
    // indices of the probe volume they read, zero for none. The header of the data names its
    // textures in the tables.
    //
    // A pipeline that reads them declares [[Prism.LightGrid.PushConstantBytes]] of push constants.
    mtd const bind(commands: *CommandList, probeVolume: u32 = 0, probeData: u32 = 0)
        where ends commands.commands
    {
        commands.setPushConstants(LightConstants{lightData: .descriptor.index, probeVolume: probeVolume, probeData: probeData})
    }

    // Releases what the grid created on `device`.
    mtd release(device: IDevice)
        where ends .slots
    {
        for ref slot in .slots
        {
            for ref light in slot.buffers
            {
                device.destroyDescriptor(light.descriptor)
                device.destroyBuffer(light.buffer)
            }
        }

        for ref pipeline in .clusterPipelines
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        .slots.clear()
        .buffer     = {}
        .descriptor = {}
        for entry in .entries
        {
            device.destroyDescriptor(entry)
        }

        .entries = [{}, {}, {}, {}, {}]
        device.destroyTexture(.emptyAtlas)
        device.destroyTexture(.ltcTable)
        device.destroySampler(.compare)
        device.destroySampler(.nearest)
        device.destroySampler(.ltcSampler)
        .emptyAtlas = {}
        .ltcTable   = {}
        .compare    = {}
        .nearest    = {}
        .ltcSampler = {}
    }
}

private impl LightGrid
{
    // Returns a buffer of frame slot `slot` of at least `words` words for the next upload of frame
    // `frame`, and makes it the current one.
    mtd takeBuffer(device: IDevice, slot: u32, frame, words, maxWords: u64)->*LightBuffer fail
    {
        if .slots.count <= slot
        {
            .slots.resize(slot + 1)
        }

        let owner = ref .slots[slot]
        if owner.frame != frame
        {
            // An earlier frame of this slot may have used more views than the last one.
            for index in owner.used until owner.buffers.count
            {
                let extra = owner.buffers[index]
                device.destroyDescriptor(extra.descriptor)
                device.destroyBuffer(extra.buffer)
            }

            owner.buffers.truncate(owner.used)
            owner.frame = frame
            owner.used  = 0
        }

        if owner.buffers.count == owner.used
        {
            owner.buffers.add({})
        }

        let result = ref owner.buffers[owner.used]
        let current = result.words.count
        if current < words or current > maxWords or (current >= 256 * 1024 and words <= current / 4)
        {
            let capacity = Math.min((words + words / 2 + 3) & ~3_u64, maxWords)
            let bytes    = capacity * 4
            let buffer   = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .CopySource, memory: .Upload}, [])
            defer #fail device.destroyBuffer(buffer)
            let descriptor = try device.createBufferDescriptor(buffer, 0, bytes)
            defer #fail device.destroyDescriptor(descriptor)
            let mapped = try device.mapBuffer(buffer)
            device.destroyDescriptor(result.descriptor)
            device.destroyBuffer(result.buffer)
            deref result = {buffer, descriptor, Swag.makeSlice(cast([*] u32, mapped.buffer), capacity)}
        }

        owner.used += 1
        .buffer     = result.buffer
        .descriptor = result.descriptor
        return result
    }
}

internal impl LightGrid
{
    // Returns the bits of `value`, as the shaders read them back with `cast #bit (f32, ...)`.
    #[Swag.Inline]
    func bits(value: f32)->u32 => cast #bit (u32, value)

    // Returns a light as the shaders read it, before any shadow.
    func recordOf(light: RenderLight)->Shading.LightRecord
    {
        // Store the upper half of the floating-point scattering bias above the kind flags.
        // Unit scattering keeps the original zero bits and needs no extra light texel.
        let scattering = bits(light.scatteringScale - 1) & 0xFFFF0000
        return {
            position: [light.position.x, light.position.y, light.position.z, light.range],
            direction: vectorOf(light.direction),
            kind: cast(u32, light.kind) | (light.twoSided ? 0x100 : 0) | (light.squaredRange ? 0x200 : 0) | scattering,
            intensity: vectorOf(light.radiance),
            shadow: Shading.NoShadowView,
            shadows: [light.bakedShadowKey << 8, 0],
            cone: [light.spotScale, light.spotOffset],
            axisX: [light.axisX.x, light.axisX.y, light.axisX.z, light.extentX],
            axisY: [light.axisY.x, light.axisY.y, light.axisY.z, light.extentY]}
    }

    // Lists the live lights of `world` in slot order, as GPU records, and the local ones to bound.
    mtd gatherLights(world: *const RenderWorld, sun: RenderLight)
    {
        .gpuLights.clear()
        .localLights.clear()
        .locals.clear()
        .localIds.clear()
        .directional.clear()
        .shadowViews.clear()
        .virtualWords.clear()
        .virtualRecords = [NoRecord, NoRecord, NoRecord, NoRecord]
        .virtualTables  = 0
        .lightWorld = world.lifetime
        let lights  = world.lights.records.toSlice()
        let sunSlot = solarLightSlot(lights, sun)
        .slotIndices.resize(lights.count)
        let count = lights.count + cast(u64, sunSlot == lights.count)
        for slot in count
        {
            let light = slot == sunSlot ? sun : lights[slot]
            if not light.live
            {
                .slotIndices[slot] = Swag.U32.Max
                continue
            }

            let index = cast(u32, .gpuLights.count)
            if slot < lights.count
            {
                .slotIndices[slot] = index
            }

            .gpuLights.add(recordOf(light))
            if light.kind == .Directional
            {
                .directional.add(index)
            }
            else
            {
                .localLights.add(index)
                .locals.add(light)
                let id = slot == sunSlot ? 0_u64 : (slot << 32) | world.lights.generations[slot]
                .localIds.add(id)
            }
        }

        // The brightest directional lights are kept.
        if .directional.count > MaxDirectionalLights
        {
            let records = ref .gpuLights

            .directional.sort(func|records|(a, b: u32)->s32
            {
                let brightnessA = Swag.vecReduceAdd(records[a].intensity)
                let brightnessB = Swag.vecReduceAdd(records[b].intensity)
                return brightnessA > brightnessB ? -1 : brightnessA < brightnessB ? 1 : a <=> b
            })
            .directional.resize(MaxDirectionalLights)
        }

        .bounds.resize(.localLights.count)
    }

    // Bounds the local lights `first` until `end` in view space, with their slices.
    mtd boundLights(first, end: u64)
    {
        let logarithmicRange = Math.log(.view.farPlane / .view.nearPlane)
        for index in first until end
        {
            var bound = .boundOf(.locals[index])
            if bound.onScreen
            {
                bound.firstSlice = .sliceOf(bound.center.z - bound.radius, logarithmicRange)
                bound.lastSlice  = .sliceOf(bound.center.z + bound.radius, logarithmicRange)
            }

            .bounds[index] = bound
        }
    }

    mtd const sliceOf(depth, logarithmicRange: f32)->u32
    {
        let slice = Math.floor(Math.log(Math.max(depth, .view.nearPlane) / .view.nearPlane) * Slices / logarithmicRange)
        return cast(u32, Math.clamp(slice, 0, cast(f32, Slices - 1)))
    }

    // Refine crowded compact lights while the upper bound on broad-light entries stays
    // proportional to the compact set. A broad light could cover every tile of each slice it
    // touches. Keep coarse tiles for bounds based on the brightness cutoff.
    mtd const tileSubdivision()->u32
    {
        let available = Math.min(.view.width / (TilesX * MinTilePixels),
                                 .view.height / (TilesY * MinTilePixels))
        if available < 2 or .bounds.count < DenseLights
        {
            return 1
        }

        let tileSlope = Math.min(.tanX / TilesX, .tanY / TilesY)
        var compact, broadSlices: u64
        for bound in .bounds where bound.onScreen
        {
            if not bound.rangeBound
            {
                return 1
            }

            let nearDepth = bound.center.z - bound.radius
            if bound.radius > .spread(nearDepth) * tileSlope
            {
                broadSlices += bound.lastSlice - bound.firstSlice + 1
            }
            else
            {
                compact += 1
            }
        }

        let subdivision = available >= MaxTileSubdivision ? MaxTileSubdivision : 2
        let tiles       = TilesX * TilesY * subdivision * subdivision
        return compact >= DenseLights and broadSlices * tiles <= compact ? subdivision : 1
    }

    // The widened bounds of unbounded lights can cover the entire view. Share that exact list.
    mtd shareFullView()->bool
    {
        let slab = .slabAxes(.view.nearPlane, .view.farPlane)
        var count = 0_u32
        for bound in .bounds where bound.onScreen
        {
            if not coversTiles(bound, slab.x, slab.y, .view.nearPlane, .view.farPlane)
            {
                return false
            }

            count += 1
        }

        if count == 0
        {
            return false
        }

        .indices.clear()
        for bound, index in .bounds where bound.onScreen
        {
            .indices.add(.localLights[index])
        }

        for cluster in .clusters.count / 2
        {
            .clusters[cluster * 2]     = 0
            .clusters[cluster * 2 + 1] = count
        }

        return true
    }

    // A view slab encloses every tile box at those depths. Test its farthest corner from
    // the center to prove full coverage without visiting individual tiles.
    func coversTiles(bound: *const LightBound, x, y: Vector2, near, far: f32)->bool
    {
        if bound.rangeBound or not bound.plane.isZero()
        {
            return false
        }

        let center = bound.center
        let corner = Vector3{Math.max(Math.abs(center.x - x.x), Math.abs(center.x - x.y)),
                             Math.max(Math.abs(center.y - y.x), Math.abs(center.y - y.y)),
                             Math.max(Math.abs(center.z - near), Math.abs(center.z - far))}
        return corner.lengthSquared() < bound.radius * bound.radius
    }

    // Lists in each slice the local lights that cross it.
    mtd binSlices()
    {
        for ref slice in .slices
        {
            slice.lights.clear()
        }

        for bound, index in .bounds where bound.onScreen
        {
            for slice in bound.firstSlice to bound.lastSlice
            {
                .slices[slice].lights.add(cast(u32, index))
            }
        }
    }

    // Returns the view depth where slice `slice` starts.
    mtd const sliceDepth(slice: u32)->f32
    {
        return .view.nearPlane * Math.pow(.view.farPlane / .view.nearPlane, cast(f32, slice) / Slices)
    }

    // Returns the tile, of `count` across the screen, of the normalized device coordinate `ndc`.
    #[Swag.Inline]
    func tile(ndc: f32, count: u32)->u32 => cast(u32, Math.clamp(Math.floor((ndc + 1) * 0.5 * count), 0, cast(f32, count - 1)))

    func tileBounds(tile, count: u32, tangent, shift, near, far: f32)->Vector2
    {
        let low  = cast(f32, tile) / count * 2 - 1
        let high = cast(f32, tile + 1) / count * 2 - 1
        return axisBounds(low, high, tangent, shift, near, far)
    }

    // Finds the view-space bounds of the tiles of slice `sliceIndex`, and the rectangle of tiles
    // each of its lights may reach.
    //
    // Writes only that slice, so slices can be clipped by parallel jobs.
    mtd clipSlice(sliceIndex: u32)
    {
        let slice = ref .slices[sliceIndex]
        let near  = .sliceDepth(sliceIndex)
        let far   = .sliceDepth(sliceIndex + 1)
        slice.near = near
        slice.far  = far
        slice.edges.resize(.tilesX + .tilesY)
        for x in .tilesX
        {
            slice.edges[x] = tileBounds(x, .tilesX, .tanX, .shift.x, .spread(near), .spread(far))
        }

        for y in .tilesY
        {
            slice.edges[.tilesX + y] = tileBounds(y, .tilesY, .tanY, .shift.y, .spread(near), .spread(far))
        }

        let slab = .slabAxes(near, far)
        slice.shared = not slice.lights.isEmpty()
        for index in slice.lights
        {
            if not coversTiles(ref .bounds[index], slab.x, slab.y, near, far)
            {
                slice.shared = false
                break
            }
        }

        if slice.shared
        {
            slice.rects.clear()
            return
        }

        slice.rects.resize(slice.lights.count)
        for boundIndex, index in slice.lights
        {
            let bound = .bounds[boundIndex]
            let c     = bound.center
            let r     = bound.radius

            // Screen rectangle of the sphere within the slab of the slice: X over depth is
            // monotonic in depth for a fixed X, so the extremes are at the slab's two depths.
            var a  = Math.max(near, c.z - r)
            var b  = Math.min(far, c.z + r)
            var x0 = 0_u32
            var y0 = 0_u32
            var x1 = .tilesX - 1
            var y1 = .tilesY - 1
            if a > 1e-4
            {
                a = .spread(a)
                b = .spread(b)
                let minX = Math.min((c.x - r) / (a * .tanX), (c.x - r) / (b * .tanX)) - .shift.x
                let maxX = Math.max((c.x + r) / (a * .tanX), (c.x + r) / (b * .tanX)) - .shift.x
                let minY = Math.min((c.y - r) / (a * .tanY), (c.y - r) / (b * .tanY)) - .shift.y
                let maxY = Math.max((c.y + r) / (a * .tanY), (c.y + r) / (b * .tanY)) - .shift.y
                if maxX < -1 or minX > 1 or maxY < -1 or minY > 1
                {
                    slice.rects[index] = NoTiles
                    continue
                }

                x0 = tile(minX, .tilesX)
                x1 = tile(maxX, .tilesX)
                y0 = tile(minY, .tilesY)
                y1 = tile(maxY, .tilesY)
            }

            slice.rects[index] = x0 | (x1 << 8) | (y0 << 16) | (y1 << 24)
        }
    }

    // Finds the clusters of slice `slice` that each of its lights reaches.
    //
    // Writes only the lists of that slice, so slices can be filled by parallel jobs.
    mtd fillSlice(sliceIndex: u32)
    {
        let slice = ref .slices[sliceIndex]
        slice.pairs.clear()
        slice.indices.clear()
        slice.shared = false
        for ref count in slice.counts
        {
            deref count = 0
        }

        if slice.lights.isEmpty()
        {
            return
        }

        .clipSlice(sliceIndex)
        if slice.shared
        {
            for index in slice.lights
            {
                slice.indices.add(.localLights[index])
            }

            return
        }

        let near    = slice.near
        let far     = slice.far
        let edges   = slice.edges.toSlice()
        let columns = edges[0 until .tilesX]
        let rows    = edges[.tilesX until .tilesX + .tilesY]
        for boundIndex, index in slice.lights
        {
            let rect = slice.rects[index]
            if rect == NoTiles
            {
                continue
            }

            let x0    = rect & 0xFF
            let x1    = (rect >> 8) & 0xFF
            let y0    = (rect >> 16) & 0xFF
            let y1    = rect >> 24
            let bound = .bounds[boundIndex]
            let reach = Shading.LightReach{vectorOf(bound.center), bound.radius, vectorOf(bound.plane)}

            // Each cluster of the rectangle is a box in view space; keep those the light reaches.
            for y in y0 to y1
            {
                let row = rows[y]
                for x in x0 to x1
                {
                    let column = columns[x]
                    if not reach.holds([column.x, row.x, near], [column.y, row.y, far])
                    {
                        continue
                    }

                    let cluster = x + y * .tilesX
                    slice.counts[cluster] += 1
                    slice.pairs.add((cast(u64, cluster) << 32) | .localLights[boundIndex])
                }
            }
        }

        // Counting sort of the hits by cluster, keeping the light order within a cluster.
        var total = 0_u32
        for ref count in slice.counts
        {
            let hits = deref count
            deref count = total
            total       += hits
        }

        slice.indices.resize(total)
        for pair in slice.pairs
        {
            let cluster = cast(u32, pair >> 32)
            slice.indices[slice.counts[cluster]] = cast(u32, pair & 0xFFFFFFFF)
            slice.counts[cluster] += 1
        }
    }

    // The passes count the lights of each cluster, give it its first entry, then list them.
    const ClusterPassCount = 3_u32

    // Returns the stage of a pass.
    func clusterShaders(pass: u32)->ShaderSources
    {
        const Swags: [ClusterPassCount] StageSource = [#run swagShader("countClusterLights", "lightclusters.swg", ClustersFile),
                                                       #run swagShader("placeClusterLists", "lightclusters.swg", ClustersFile),
                                                       #run swagShader("listClusterLights", "lightclusters.swg", ClustersFile)]
        return {compute: Swags[pass], name: "lightclusters.comp"}
    }

    // Creates on `device` the compute pipelines of [[LightGrid.recordClusters]], once.
    mtd prepareClusters(device: IDevice) fail
    {
        if .clusterPipelines[0].isValid()
        {
            return
        }

        var wanted: Array!{ComputePipelineDesc}
        for pass in ClusterPassCount
        {
            wanted.add({shaders: clusterShaders(pass), pushConstantBytes: cast(u32, #sizeof(Shading.LightClusterPush))})
        }

        try requirePipelines(device, wanted.toSlice())
        defer #fail
        {
            for ref pipeline in .clusterPipelines
            {
                device.destroyPipeline(deref pipeline)
                deref pipeline = {}
            }
        }

        for pass in ClusterPassCount
        {
            .clusterPipelines[pass] = try device.createComputePipeline({shaders: clusterShaders(pass), pushConstantBytes: cast(u32, #sizeof(Shading.LightClusterPush))})
        }
    }

    // Records the passes that fill the cluster table and the light index list of the uploaded
    // light data from the inputs of the last build, made with `onGpu`. The light data is in the
    // `ShaderWrite` state, and stays in it.
    mtd const recordClusters(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands => LightClusterPass.of(me).recordClusters(commands)

    // Packs the inputs of the GPU build from the clipped slices, as `shaders/lightclusters.swg`
    // reads them, and the most light indices its lists can take: every tile of every rectangle.
    mtd packClusterInputs()
        where ends .buildWords
    {
        let tiles = .tilesX + .tilesY
        for slice, number in .slices
        {
            if slice.shared
            {
                .sharedSlices |= 1_u32 << number
                .indexCapacity += slice.lights.count
                .buildWords.add([bits(slice.near), bits(slice.far), 0_u32, cast(u32, slice.lights.count)])
                continue
            }

            var count = 0_u32
            for rect in slice.rects where rect != NoTiles
            {
                let columns = ((rect >> 8) & 0xFF) - (rect & 0xFF) + 1
                let rows    = (rect >> 24) - ((rect >> 16) & 0xFF) + 1
                .indexCapacity += cast(u64, columns * rows)
                count += 1
            }

            .buildWords.add([bits(slice.near), bits(slice.far), 0_u32, count])
        }

        for slice in .slices
        {
            for edge in slice.edges.toSlice()[0 until tiles]
            {
                .buildWords.add([bits(edge.x), bits(edge.y)])
            }
        }

        for bound, index in .bounds
        {
            let p = bound.plane
            .buildWords.add([bits(bound.center.x), bits(bound.center.y), bits(bound.center.z), bits(bound.radius),
                             bits(p.x), bits(p.y), bits(p.z), bits(p.w), .localLights[index]])
        }

        // Bin sparse slices in 8 by 8 tiles. Keep the compact linear list
        // for small slices and for lights covering many bins.
        let base    = .buildWords.count
        let columns = (.tilesX + 7) / 8
        let bins    = columns * ((.tilesY + 7) / 8)
        for ref slice, number in .slices
        {
            let header = number * 4 + 2
            let count  = .buildWords[header + 1]
            let first  = cast(u32, (.buildWords.count - base) / 2)
            .buildWords[header] = first
            if slice.shared
            {
                for index in slice.lights
                {
                    .buildWords.add([index, NoTiles])
                }

                continue
            }

            if count >= 32 and bins > 1
            {
                slice.counts.resize(bins)
                slice.counts.fill(0)
                var copies = 0_u64
                for rect in slice.rects where rect != NoTiles
                {
                    for y in ((rect >> 19) & 31) to (rect >> 27)
                    {
                        for x in ((rect >> 3) & 31) to ((rect >> 11) & 31)
                        {
                            slice.counts[y * columns + x] += 1
                            copies += 1
                        }
                    }

                    if copies > cast(u64, count) * 4
                    {
                        break
                    }
                }

                if copies <= cast(u64, count) * 4
                {
                    .buildWords[header + 1] = Swag.U32.Max
                    var cursor = first + bins
                    for ref size in slice.counts
                    {
                        .buildWords.add([cursor, deref size])
                        let next = cursor + deref size
                        deref size = cursor
                        cursor     = next
                    }

                    .buildWords.resize(.buildWords.count + copies * 2)
                    for rect, index in slice.rects where rect != NoTiles
                    {
                        for y in ((rect >> 19) & 31) to (rect >> 27)
                        {
                            for x in ((rect >> 3) & 31) to ((rect >> 11) & 31)
                            {
                                let bin = y * columns + x
                                let at  = base + cast(u64, slice.counts[bin]) * 2
                                .buildWords[at]     = slice.lights[index]
                                .buildWords[at + 1] = rect
                                slice.counts[bin]   += 1
                            }
                        }
                    }

                    continue
                }
            }

            for rect, index in slice.rects where rect != NoTiles
            {
                .buildWords.add([slice.lights[index], rect])
            }
        }
    }

    // Under storage pressure, tiles share their slice's light list. If even those lists do
    // not fit, all clusters share the visible lights. Shading still tests each light's falloff.
    mtd shareClusterLists(maxIndices: u64) fail
    {
        var candidates, visible = 0_u64
        for slice in .slices
        {
            candidates += slice.lights.count
        }

        for bound in .bounds where bound.onScreen
        {
            visible += 1
        }

        if visible > maxIndices
        {
            fail GpuMemoryBudgetError{"the visible lights exceed the storage buffer range"}
        }

        .clustersOnGpu = false
        .buildWords.clear()
        .indices.clear()
        let byDepth = candidates <= maxIndices
        if not byDepth
        {
            for bound, index in .bounds where bound.onScreen
            {
                .indices.add(.localLights[index])
            }
        }

        let tiles = .tilesX * .tilesY
        for slice in Slices
        {
            let first = byDepth ? cast(u32, .indices.count) : 0_u32
            if byDepth
            {
                for index in .slices[slice].lights
                {
                    .indices.add(.localLights[index])
                }
            }

            let count = cast(u32, .indices.count) - first
            for cluster in tiles * slice until tiles * (slice + 1)
            {
                .clusters[cluster * 2]     = first
                .clusters[cluster * 2 + 1] = count
            }
        }
    }

    // Joins the slices into the cluster table and the index list, cluster by cluster.
    mtd joinSlices()
        where ends .indices
    {
        .indices.clear()
        let tiles = .tilesX * .tilesY
        for slice, sliceIndex in .slices
        {
            let base = cast(u32, .indices.count)
            for tileIndex in tiles
            {
                // After the sort, each count is the end of its cluster in the slice.
                let end     = slice.shared ? cast(u32, slice.indices.count) : slice.counts[tileIndex]
                let first   = not slice.shared and tileIndex ? slice.counts[tileIndex - 1] : 0
                let cluster = tileIndex + cast(u32, sliceIndex) * tiles
                .clusters[cluster * 2]     = base + first
                .clusters[cluster * 2 + 1] = end - first
            }

            .indices.add(slice.indices.toSlice())
        }
    }

    // Places the sections of the light data in upload order; shadow views planned after the
    // build move the clusters and the indices.
    mtd fillSections()
    {
        let shadowFirst  = HeaderTexels + cast(u32, .gpuLights.count) * LightTexels
        let virtualFirst = shadowFirst + cast(u32, .shadowViews.count) * ShadowViewTexels
        let clusterFirst = virtualFirst + cast(u32, .virtualWords.count) / 4 + .virtualTables
        let indexFirst   = clusterFirst + (cast(u32, .clusters.count) + 3) / 4
        .header.sections = [HeaderTexels, shadowFirst, clusterFirst, indexFirst]
        for record, slot in .virtualRecords
        {
            .header.directional[slot].w = record == NoRecord ? 0 : virtualFirst + record
        }
    }

    // Fills the header of the light data.
    mtd fillHeader()
    {
        let m     = .view.view.m
        let range = Math.log(.view.farPlane / .view.nearPlane)
        with ref .header
        {
            .viewDepth    = [-m[0, 2], -m[1, 2], -m[2, 2], -m[3, 2]]
            .clusterScale = [cast(f32, me.tilesX) / me.view.width,
                             cast(f32, me.tilesY) / me.view.height,
                             Slices / range,
                             -cast(f32, Slices) * Math.log(me.view.nearPlane) / range]
            .clusterCounts = [me.tilesX, me.tilesY, Slices, cast(u32, me.directional.count)]
        }

        .fillSections()
        for light, index in .directional
        {
            .header.directional[index].x = light
            .gpuLights[light].shadows.y  = cast(u32, index)
        }
    }
}

// The compute pass of a frame that lists the lights of each cluster on the GPU, before the passes
// that read them.
//
// It takes what it dispatches from the grid when it is declared, so that the grid may build the
// lights of the next frame while the pass records.
internal struct LightClusterPass
{
    data:      GraphResource     // The light data, imported.
    buffer:    BufferHandle
    groups:    u32
    constants: Shading.LightClusterPush
    pipelines: [3] PipelineHandle
}

internal impl LightClusterPass
{
    // Returns the pass that lists the lights of the last build of `grid` on the GPU.
    func of(grid: *const LightGrid)->LightClusterPass
    {
        return {buffer: grid.buffer,
                groups: (grid.tilesX * grid.tilesY * LightGrid.Slices + LightGrid.ClusterGroup - 1) / LightGrid.ClusterGroup,
                constants: {grid.descriptor.index, cast(u32, grid.buildFirst), cast(u32, grid.bounds.count), grid.sharedSlices},
                pipelines: grid.clusterPipelines}
    }

    // Records the dispatches that count, place and list the lights of each cluster.
    mtd const recordClusters(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands
    {
        var barrier = Barrier.ofBuffer(.buffer, .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute

        commands.setPipeline(.pipelines[0])
        commands.setPushConstants(.constants)
        commands.dispatch(.groups)
        commands.barrier(barrier)
        commands.setPipeline(.pipelines[1])
        commands.setPushConstants(.constants)
        commands.dispatch(1)
        commands.barrier(barrier)
        commands.setPipeline(.pipelines[2])
        commands.setPushConstants(.constants)
        commands.dispatch(.groups)
    }
}

internal impl IRenderPass for LightClusterPass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems) => .recordClusters(commands)
}
