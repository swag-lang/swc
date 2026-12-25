#global public

using Core, Core.Math

// The camera a [[Prism.LightGrid]] is built for.
//
// The grid divides the view frustum of a perspective `projection` into clusters: tiles of the
// `width` by `height` pixel viewport, by slices of view depth spaced logarithmically from
// `nearPlane` to `farPlane`.
struct LightView
{
    public
    {
        view:       Matrix4x4     // World to camera space, for row vectors; the camera looks along -Z.
        projection: Matrix4x4     // Perspective projection of the camera.
        nearPlane:  f32 = 0.1     // Distance of the near clip plane, positive.
        farPlane:   f32 = 100     // Distance of the far clip plane, beyond `nearPlane`.
        width:      u32 = 1       // Viewport width in pixels.
        height:     u32 = 1       // Viewport height in pixels.
        exposure:   f32 = 1       // Exposure scale of the frame, which sets how far a light counts.
    }
}

// The first texels of the light data: what the shaders need before any light.
internal struct LightHeader
{
    viewDepth:     Vector4      // Dotted with a world point and one, gives its distance along the view axis.
    clusterScale:  Vector4      // Tiles per pixel in X and Y, then the scale and bias of the slice of a log depth.
    clusterCounts: [4] u32      // Tiles across, tiles down, slices, directional lights.
    sections:      [4] u32      // First texel of the lights, the shadow views, the clusters and the light indices.
    directional:   [16] u32     // Per directional light: light index, first shadow view, cascade count, texel of its virtual shadow record or zero.
    cascadeSplits: [16] f32     // Per directional light, four by four: the far view depth of each cascade.
    shadowAtlas:   Vector4      // One over the atlas size, the atlas size, the PCF radius in texels, the widest soft shadow filter in texels.
    medium:        Vector4      // Fog that dims directional light: density at the base height, base height, height falloff, reach; zero density for none.
    textures:      [4] u32      // Table entries of the shadow atlas and of the table of linearly transformed cosines, then of the comparison sampler and of the nearest sampler.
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

// One light as the shaders read it: six texels of four words.
//
// The texels hold the position and range; the direction and the kind (the two-sided flag in bit
// 8); the radiance and the first shadow view; the spot falloff, the shadow view count and the
// slot among the directional lights, or the cube faces with a view of another local light, a bit
// each; then the X axis and the X extent, and the Y axis and the Y extent of the shape, as
// [[RenderLight]] defines them.
internal struct GpuLight
{
    words: [24] u32
}

// One shadow view as the shaders read it: eight texels of four words.
//
// The first four texels are the columns of the transform from world space to the atlas, texture
// coordinates in X and Y and depth in Z, all from zero to one. The fifth holds the rectangle of the
// view in the atlas, in texture coordinates, which filtering stays inside. The sixth holds the
// size of a texel in world units (at distance one for a perspective view), whether the view is a
// perspective, and how many texels the normal offset moves a receiver. The seventh turns a depth
// `d` of the atlas back into a distance from the light along the view axis: `1 / (x d + y)` for
// a perspective view, `x d + y` for an orthographic one. Its last two words index the first
// shadow filter and sampler. The eighth texel starts with the optional second filter.
internal struct GpuShadowView
{
    words: [32] u32
}

#assert(#sizeof(GpuLight) == LightGrid.LightTexels * 16)
#assert(#sizeof(GpuShadowView) == LightGrid.ShadowViewTexels * 16)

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
    visible:    bool     // Whether some slice of the view may see it.
    rangeBound: bool     // The sphere encloses the full authored range, including the zero falloff.
}

// What one slice job produces: the lights of each of its clusters, cluster after cluster.
internal struct LightSlice
{
    lights:  Array!{u32}         // Bound indices of the lights crossing the slice.
    rects:   Array!{u32}         // Per light of `lights`, its tiles: first and last column and row by bytes, or `LightGrid.NoTiles`.
    edges:   Array!{Vector2}     // View-space X bounds of each tile column, then Y bounds of each tile row, over the slice.
    near:    f32                 // View depth where the slice starts.
    far:     f32                 // View depth where it ends.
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
// that shaders index through [[Prism.LightGrid.glslSource]]. Each frame in flight has its own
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
    // Inputs of the current build.
    view:         LightView
    tanX:         f32      // Half width of the view at depth one, at every depth of an orthographic view.
    tanY:         f32      // Half height of the view at depth one, at every depth of an orthographic view.
    orthographic: bool     // Whether the view keeps its extent at every depth.
    cutoff:       f32      // Illuminance below which a light is ignored, before exposure.
    tilesX:       u32 = TilesX
    tilesY:       u32 = TilesY

    // Lights in GPU order: every live light of the world, in slot order.
    gpuLights:   Array!{GpuLight}
    slotIndices: Array!{u32}             // GPU index of each world slot, or `Swag.U32.Max`.
    localLights: Array!{u32}             // GPU index of each local light, in bound order.
    locals:      Array!{RenderLight}     // Each light other than a directional one, in bound order.
    bounds:      Array!{LightBound}      // One per local light.
    directional: Array!{u32}             // GPU indices of the directional lights.
    slices:      Array!{LightSlice}
    clusters:    Array!{u32}     // Per cluster: first index and count.
    indices:     Array!{u32}     // Light indices of every cluster, in cluster order.
    shadowViews: Array!{GpuShadowView}
    header:      LightHeader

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
    buildWords:       Array!{u32}            // Inputs of the GPU build, as `shaders/lightclusters.comp` reads them.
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

    // Illuminance, after exposure, below which a light without range counts as gone. At 1/4096
    // of display white, the cut is far below an 8-bit step of the output.
    const ExposedCutoff = 1.0 / 4096.0

    // Local lights one bounding job handles, and the number of local lights from which the build
    // runs as parallel jobs. Measured on four cores with the city of the `lightgrid` stress test:
    // 512 lights take 155 us serial and 206 us as jobs, 2048 take 495 and 505 us, 10000 take
    // 2.6 and 1.7 ms. Below the threshold, starting jobs costs more than the work.
    const BoundChunk     = 2048_u64
    const ParallelLights = 2048_u64

    // Texels of the header that starts the light data.
    internal const HeaderTexels = cast(u32, #sizeof(LightHeader) / 16)

    // Bytes of the push constants [[Prism.LightGrid.bind]] pushes: the index of the light data,
    // padded to a texel.
    const PushConstantBytes = 16_u32

    // Texels of one light and of one shadow view in the light data.
    internal const LightTexels      = 6_u32
    internal const ShadowViewTexels = 8_u32

    // Words of one light bound among the inputs of the GPU build, and the tiles of a light that
    // misses the screen in a slice.
    internal const BoundWords = 9_u32
    internal const NoTiles    = Swag.U32.Max

    // Invocations of a work group of the passes that count and list the lights of each cluster.
    internal const ClusterGroup = 64_u32

    private const LightsSource   = #run shaderText(#include("shaders/lights.glsl"))
    private const ClustersSource = #run shaderText(#include("shaders/lightclusters.comp"))
    private const ClustersFile   = #include("shaders/lightclusters.swg")

    // Returns the GLSL functions that read the lights of the grid at a surface point.
    //
    // The source does not depend on the pass that includes it: a forward pass, a transparent
    // pass, or a compute pass resolving a visibility buffer gives each function the world
    // position and the pixel. Punctual lights follow the Khronos glTF Sample Viewer:
    // - `lightList(worldPosition, pixel)` lists the lights reaching a point: the directional
    //   lights, then the lights of its cluster; `lightListLight(list, i)` reads one;
    // - `lightPointToLight(light, worldPosition)` and `lightIntensity(light, pointToLight)` give
    //   the direction and the illuminance, with the KHR_lights_punctual range and cone falloff;
    // - `lightShadow(light, worldPosition, normal, viewDepth, pixel)` is the fraction of the
    //   light that reaches the point, from the shadow atlas, one without a shadow; a sized light
    //   casts a contact-hardening soft shadow.
    //
    // Sized lights are integrated over their shape: `lightLtcEntry` reads the table of
    // [[Prism.LtcTable]], `lightLtcTransform` builds the transform of a lobe, and
    // `lightShapeFormFactor` returns the form factor of the light through it, horizon clipped;
    // `lightSunDirection` is the representative point of the sun disk. The material functions of
    // the renderer turn them into the radiance of each layer.
    //
    // Insert it after the prelude of a stage that defines `PRISM_LIGHTS`. It reads the light data
    // from the bindless buffer table, at the index the push constants of [[Prism.LightGrid.bind]]
    // carry, and its textures through the table entries the header of the data names.
    func glslSource()->string => LightsSource

    // The surface and volumetric light paths integrate the same height profile.
    internal func heightIntegralSource()->string
    {
        let source = LightsSource
        let first  = Utf8.indexOf(source, "//@height integral: begin")
        let last   = Utf8.indexOf(source, "//@height integral: end")
        Swag.assert(first < last and last != Swag.U64.Max, "the light code lost its height integral")
        return source[first until last]
    }

    // Returns the page addressing of the virtual shadow maps within [[LightGrid.glslSource]]: its
    // constants, the placement of a point on a drawn page, the bilinear visibility of a point, and
    // with `PRISM_VIRTUAL_MARKS` the marking of the pages a point reads. It reads the light data
    // through `lightTexel(index)` alone, which a stage that does not insert the light code declares
    // before it, as the volumetric fog does.
    internal func virtualPagesSource()->string
    {
        let source = LightsSource
        let first  = Utf8.indexOf(source, "//@virtual pages: begin")
        let last   = Utf8.indexOf(source, "//@virtual pages: end")
        Swag.assert(first < last and last != Swag.U64.Max, "the light code lost the markers of its virtual pages")
        return source[first until last]
    }

    mtd opDrop()
    {
        Swag.assert(not .buffer.isValid(), "release the light grid's buffer before dropping it")
    }

    // Builds the cluster lists of the lights of `world` seen from `view`.
    //
    // Replaces the shadow views of the previous build.
    mtd build(world: *const RenderWorld, view: LightView) => .buildWithSun(world, view, {})

    // With `onGpu`, the build stops at the screen rectangles of the lights in each slice, and the
    // passes of [[LightGrid.recordClusters]] list them on the GPU after the upload.
    internal mtd buildWithSun(world: *const RenderWorld, view: LightView, sun: RenderLight, refineTiles: bool = false, onGpu: bool = false)
    {
        .clustersOnGpu = false
        .view          = view
        .tanX          = 1 / Math.max(Math.abs(view.projection.m[0, 0]), 1e-6)
        .tanY          = 1 / Math.max(Math.abs(view.projection.m[1, 1]), 1e-6)
        .orthographic  = view.projection.m[2, 3] == 0
        .cutoff        = ExposedCutoff / Math.max(view.exposure, 1e-30)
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
            let words = .gpuLights[light].words
            let sum   = cast #bit (f32, words[8]) + cast #bit (f32, words[9]) + cast #bit (f32, words[10])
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
        let indexWords  = .clustersOnGpu ? .indexCapacity : .indices.count
        let clusterWord = cast(u64, .header.sections[2]) * 4
        let indexWord   = cast(u64, .header.sections[3]) * 4
        let words       = indexWord + ((indexWords + 3) & ~3_u64) + .buildWords.count
        .buildFirst = words - .buildWords.count

        .header.textures = [.shadowAtlas.isValid() ? .atlasEntry : .entries[0].index, .entries[1].index, .entries[2].index, .entries[3].index]
        let target = try .takeBuffer(device, slot, frame, words)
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
    mtd takeBuffer(device: IDevice, slot: u32, frame: u64, words: u64)->*LightBuffer fail
    {
        if .slots.count <= slot
        {
            .slots.resize(slot + 1)
        }

        let owner = ref .slots[slot]
        if owner.frame != frame
        {
            owner.frame = frame
            owner.used  = 0
        }

        if owner.buffers.count == owner.used
        {
            owner.buffers.add({})
        }

        let result = ref owner.buffers[owner.used]
        owner.used += 1
        if result.words.count < words
        {
            device.destroyDescriptor(result.descriptor)
            device.destroyBuffer(result.buffer)
            deref result = {}
            let capacity = (words + words / 2 + 3) & ~3_u64
            let bytes    = capacity * 4
            result.buffer     = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .CopySource, memory: .Upload}, [])
            result.descriptor = try device.createBufferDescriptor(result.buffer, 0, bytes)
            var mapped = try device.mapBuffer(result.buffer)
            result.words = Swag.makeSlice(cast([*] u32, mapped.buffer), capacity)
        }

        .buffer     = result.buffer
        .descriptor = result.descriptor
        return result
    }
}

internal impl LightGrid
{
    // Returns the bits of `value`, as the shaders read them back with `uintBitsToFloat`.
    #[Swag.Inline]
    func bits(value: f32)->u32 => cast #bit (u32, value)

    // Lists the live lights of `world` in slot order, as GPU records, and the local ones to bound.
    mtd gatherLights(world: *const RenderWorld, sun: RenderLight)
    {
        .gpuLights.clear()
        .localLights.clear()
        .locals.clear()
        .directional.clear()
        .shadowViews.clear()
        .virtualWords.clear()
        .virtualRecords = [NoRecord, NoRecord, NoRecord, NoRecord]
        .virtualTables  = 0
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

            var gpu: GpuLight
            // Store the upper half of the floating-point scattering bias above the kind flags.
            // Unit scattering keeps the original zero bits and needs no extra light texel.
            let scattering = bits(light.scatteringScale - 1) & 0xFFFF0000
            let kind = cast(u32, light.kind) | (light.twoSided ? 0x100 : 0) | scattering
            gpu.words = [bits(light.position.x), bits(light.position.y), bits(light.position.z), bits(light.range),
                         bits(light.direction.x), bits(light.direction.y), bits(light.direction.z), kind,
                         bits(light.radiance.x), bits(light.radiance.y), bits(light.radiance.z), Swag.U32.Max,
                         bits(light.spotScale), bits(light.spotOffset), 0, 0,
                         bits(light.axisX.x), bits(light.axisX.y), bits(light.axisX.z), bits(light.extentX),
                         bits(light.axisY.x), bits(light.axisY.y), bits(light.axisY.z), bits(light.extentY)]
            .gpuLights.add(gpu)
            if light.kind == .Directional
            {
                .directional.add(index)
            }
            else
            {
                .localLights.add(index)
                .locals.add(light)
            }
        }

        // The brightest directional lights are kept.
        if .directional.count > MaxDirectionalLights
        {
            let records = ref .gpuLights

            func brightness(records: *Array!{GpuLight}, index: u32)->f32
            {
                let words = records[index].words
                return cast #bit (f32, words[8]) + cast #bit (f32, words[9]) + cast #bit (f32, words[10])
            }

            .directional.sort(func|records|(a, b: u32)->s32
            {
                let brightnessA = brightness(records, a)
                let brightnessB = brightness(records, b)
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
            .bounds[index] = .boundOf(.locals[index], logarithmicRange)
        }
    }

    mtd const sliceOf(depth, logarithmicRange: f32)->u32
    {
        let slice = Math.floor(Math.log(Math.max(depth, .view.nearPlane) / .view.nearPlane) * Slices / logarithmicRange)
        return cast(u32, Math.clamp(slice, 0, cast(f32, Slices - 1)))
    }

    // Returns the view-space sphere around what `light` reaches, the plane that cuts it for a
    // one-sided light, and the slices it crosses.
    mtd const boundOf(light: RenderLight, logarithmicRange: f32)->LightBound
    {
        var result: #returntype
        let reach  = light.reach(.cutoff)
        var center = light.position
        result.radius     = reach
        result.rangeBound = light.range > 0 and reach == light.range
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
        if result.visible
        {
            result.firstSlice = .sliceOf(nearest, logarithmicRange)
            result.lastSlice  = .sliceOf(farthest, logarithmicRange)
        }

        return result
    }

    // Crowds of compact local lights benefit from smaller screen tiles. A sphere that reaches
    // farther than a coarse tile can cover many fine tiles, so keep the coarse lists for those
    // views and for bounds that depend on the brightness cutoff rather than the authored range.
    mtd const tileSubdivision()->u32
    {
        let available = Math.min(.view.width / (TilesX * MinTilePixels),
                                 .view.height / (TilesY * MinTilePixels))
        if available < 2 or .bounds.count < DenseLights
        {
            return 1
        }

        let tileSlope = Math.min(.tanX / TilesX, .tanY / TilesY)
        var visible   = 0_u32
        for bound in .bounds where bound.visible
        {
            let nearDepth = bound.center.z - bound.radius
            if not bound.rangeBound or bound.radius > .spread(nearDepth) * tileSlope
            {
                return 1
            }

            visible += 1
        }

        if visible < DenseLights
        {
            return 1
        }

        return available >= MaxTileSubdivision ? MaxTileSubdivision : 2
    }

    // Lists in each slice the local lights that cross it.
    mtd binSlices()
    {
        for ref slice in .slices
        {
            slice.lights.clear()
        }

        for bound, index in .bounds where bound.visible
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

    // Returns how many times wider the view is at `depth` than at depth one.
    #[Swag.Inline]
    mtd const spread(depth: f32)->f32 => .orthographic ? 1 : depth

    func tileBounds(tile, count: u32, tangent, near, far: f32)->Vector2
    {
        let low  = (cast(f32, tile) / count * 2 - 1) * tangent
        let high = (cast(f32, tile + 1) / count * 2 - 1) * tangent
        return {Math.min(low * near, low * far), Math.max(high * near, high * far)}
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
            slice.edges[x] = tileBounds(x, .tilesX, .tanX, .spread(near), .spread(far))
        }

        for y in .tilesY
        {
            slice.edges[.tilesX + y] = tileBounds(y, .tilesY, .tanY, .spread(near), .spread(far))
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
                let minX = Math.min((c.x - r) / (a * .tanX), (c.x - r) / (b * .tanX))
                let maxX = Math.max((c.x + r) / (a * .tanX), (c.x + r) / (b * .tanX))
                let minY = Math.min((c.y - r) / (a * .tanY), (c.y - r) / (b * .tanY))
                let maxY = Math.max((c.y + r) / (a * .tanY), (c.y + r) / (b * .tanY))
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
        for ref count in slice.counts
        {
            deref count = 0
        }

        if slice.lights.isEmpty()
        {
            return
        }

        .clipSlice(sliceIndex)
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
            let c     = bound.center
            let r     = bound.radius

            let dz        = Math.max(Math.max(near - c.z, c.z - far), 0)
            let dzSquared = dz * dz
            let radiusSq  = r * r
            let plane     = bound.plane
            let oneSided  = plane.w != 0 or plane.x != 0 or plane.y != 0 or plane.z != 0
            let depthEdge = plane.z > 0 ? far : near

            // Each cluster of the rectangle is a box in view space; keep those the sphere touches.
            for y in y0 to y1
            {
                let minY = rows[y].x
                let maxY = rows[y].y
                let dy   = Math.max(Math.max(minY - c.y, c.y - maxY), 0)
                let dySq = dy * dy
                for x in x0 to x1
                {
                    let minX = columns[x].x
                    let maxX = columns[x].y
                    let dx   = Math.max(Math.max(minX - c.x, c.x - maxX), 0)
                    if dx * dx + dySq + dzSquared > radiusSq
                    {
                        continue
                    }

                    // The corner of the box farthest along the plane normal is behind it.
                    if oneSided
                    {
                        let front = (plane.x > 0 ? maxX : minX) * plane.x +
                                    (plane.y > 0 ? maxY : minY) * plane.y +
                                    depthEdge * plane.z + plane.w
                        if front < 0
                        {
                            continue
                        }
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

    // Returns the GLSL text of a pass.
    func clusterSource(pass: u32)->String
    {
        const Names: [ClusterPassCount] string = ["COUNT", "OFFSETS", "LIST"]
        var result = String.from("#version 450\n#define LIGHT_CLUSTERS_")
        result += Names[pass]
        result += "\n"
        result += ClustersSource
        return result
    }

    // Returns the stage of a pass, from its GLSL text.
    func clusterShaders(pass: u32, glsl: string)->ShaderSources
    {
        const Swags: [ClusterPassCount] string = [#run swagShader("countClusterLights", "lightclusters.swg", ClustersFile),
                                                  #run swagShader("placeClusterLists", "lightclusters.swg", ClustersFile),
                                                  #run swagShader("listClusterLights", "lightclusters.swg", ClustersFile)]
        return {glslCompute: glsl, swagCompute: Swags[pass], name: "lightclusters.comp"}
    }

    // Creates on `device` the compute pipelines of [[LightGrid.recordClusters]], once.
    mtd prepareClusters(device: IDevice) fail
    {
        if .clusterPipelines[0].isValid()
        {
            return
        }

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
            let source = clusterSource(pass)
            .clusterPipelines[pass] = try device.createComputePipeline({shaders: clusterShaders(pass, source), pushConstantBytes: cast(u32, #sizeof(Shading.LightClusterPush))})
        }
    }

    // Records the passes that fill the cluster table and the light index list of the uploaded
    // light data from the inputs of the last build, made with `onGpu`. The light data is in the
    // `ShaderWrite` state, and stays in it.
    mtd const recordClusters(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands => LightClusterPass.of(me).recordClusters(commands)

    // Packs the inputs of the GPU build from the clipped slices, as `shaders/lightclusters.comp`
    // reads them, and the most light indices its lists can take: every tile of every rectangle.
    mtd packClusterInputs()
        where ends .buildWords
    {
        let tiles = .tilesX + .tilesY
        .buildWords.clear()
        .indexCapacity = 0
        for slice in .slices
        {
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
                let end     = slice.counts[tileIndex]
                let first   = tileIndex ? slice.counts[tileIndex - 1] : 0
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
            .header.directional[slot * 4 + 3] = record == NoRecord ? 0 : virtualFirst + record
        }
    }

    // Fills the header of the light data.
    mtd fillHeader()
    {
        let m     = .view.view.m
        let range = Math.log(.view.farPlane / .view.nearPlane)
        with ref .header
        {
            .viewDepth    = {-m[0, 2], -m[1, 2], -m[2, 2], -m[3, 2]}
            .clusterScale = {cast(f32, me.tilesX) / me.view.width,
                             cast(f32, me.tilesY) / me.view.height,
                             Slices / range,
                             -cast(f32, Slices) * Math.log(me.view.nearPlane) / range}
            .clusterCounts = [me.tilesX, me.tilesY, Slices, cast(u32, me.directional.count)]
        }

        .fillSections()
        for light, index in .directional
        {
            .header.directional[index * 4] = light
            .gpuLights[light].words[15]    = cast(u32, index)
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
                constants: {grid.descriptor.index, cast(u32, grid.buildFirst), cast(u32, grid.bounds.count), 0},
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
