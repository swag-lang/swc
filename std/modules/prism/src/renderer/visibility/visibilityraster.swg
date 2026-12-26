#global internal

using Core, Core.Math

// The buffers of the software rasterization of one frame, as its passes declare them.
struct VisibilityRasterFrame
{
    texels:   GraphResource     // The 64-bit visibility buffer, one texel per pixel.
    tail:     GraphResource     // The hardware tail: the arguments of its opaque and masked draws, a triangle per entry, then the first group of each bucket in the dispatches of the buckets.
    dispatch: GraphResource     // The arguments of the dispatches of the opaque and of the masked buckets.
    width:    u32
}

impl VisibilityRasterFrame
{
    // Reports whether the frame rasterizes in software.
    mtd const isValid()->bool => .texels.isValid()
}

// Software rasterization of the small triangles of the visibility buffer (std.prism.028), as
// Nanite rasterizes its small clusters in compute.
//
// With [[Prism.RenderSettings.softwareRaster]], a frame through the visibility buffer keeps a
// 64-bit texel per pixel in a storage buffer: the depth of the nearest surface, a 32-bit float,
// in the high word, its payload in the low word, so that the smallest texel is the nearest
// surface and a 64-bit atomic minimum keeps it. Depth ties keep the smaller payload, which orders
// the draws and their triangles as a hardware depth test keeps the first drawn. The payload names
// a chunk of 64 triangles of one draw in 25 bits, the triangle in the chunk in 6 bits, and the
// face seen in one: a frame holds up to 2^25 - 1 chunks, almost 2^31 triangles. A table gives the
// draw of each chunk; a draw the resolve shades has a chunk per 64 triangles, any other draw one
// chunk. The last payload names the surface of the visibility texture instead.
//
// The draws the resolve shades that are neither deformed nor drawn at a level of detail leave the
// visibility pass. A compute pass empties the buffer, then classifies their triangles, one
// invocation each and one group per chunk ([[VisibilityRasterPass]]): it drops what lies past a
// plane of the view, the back faces of a single-sided draw and what covers no pixel center, and
// appends the triangles with a corner outside the view or past the near plane to a list that the
// visibility pass draws through the hardware with one indirect draw, the hardware tail, after its
// own draws. The rest goes to one raster per cluster of the raster, as Nanite bins its clusters:
// a chunk of a CPU draw or of an instance, or a whole streamed cluster of the GPU
// cut, whose chunks one group classifies together. When the boxes of pixel centers of the other
// triangles of the cluster hold more than `smallPixels` pixels on average, their edges spanning
// more pixels than the compute pass draws well, the cluster goes to the hardware: a streamed
// cluster whose bucket has mesh pipelines is appended whole to the list of its bucket in the mesh
// tail, which the visibility pass draws through the mesh stages, its clipped triangles included;
// any other joins the tail of the vertex stage triangle by triangle. Otherwise the pass
// rasterizes the triangles with 64-bit atomics, but for a triangle too wide for its 32-bit edge
// functions. A compute
// pass then merges what the visibility pass drew into the buffer ([[VisibilityMergePass]]), whose
// depth goes to the scene color ([[VisibilityDepthPass]]) and which the classification of the
// pixels reads instead of the visibility texture ([[VisibilityTiles]]).
//
// A masked draw is rasterized apart, by a pipeline of its own over chunks of its own, so that the
// opaque chunks pay nothing for it. Its pixels pass the alpha test of its
// material as Nanite's programmable raster tests them: the base color alpha, times the opacity
// map, sampled through bindless textures at the coordinates of the pixel center and compared with
// the cutoff, as the visibility pass tests it, with the differences of the coordinates across the
// pixel quad as gradients, as the visibility pass's quad derivatives take them. Through nearest
// texels the coverage equals the hardware's; filtered, a pixel center whose interpolated
// coordinates differ from the hardware's in their last bits may fall on the other side of the
// cutoff where the alpha crosses it, 0.25 percent of the covered pixels of the masked cards of
// the tests on lavapipe, 0.07 percent of those of a masked mesh of streamed clusters. That
// difference stays: Vulkan bounds the precision of the interpolation of attributes without fixing
// its arithmetic, and each implementation evaluates plane equations of its own (lavapipe sets
// them up from the window positions of the corners and steps them over each pixel quad, in code
// its compiler may fuse), so no interpolation in the compute pass gives every device's
// coordinates to the bit. Its tail is a second indirect draw, whose fragments pass the same test
// as the visibility pass's. Only a masked draw of one coordinate set and no vertex color is
// rasterized ([[VisibilityRaster.rasterizes]]); the others keep the hardware.
//
// The first lists of the buckets of instances culled ([[GpuCulling]]) or clusters cut on the GPU
// that the resolve shades are rasterized the same way, out of the visibility pass. Their chunks
// follow those of the CPU draws: each bucket takes the chunks of the most instances or clusters
// its first list holds, those of an instance or cluster together. The pass that empties the buffer
// counts the chunks of the instances and clusters the lists hold and writes the arguments of two
// indirect dispatches of one group per chunk, one for the opaque buckets and one for the masked
// ones, which follow the dispatches of the CPU draws. A frame admits software draws and buckets
// while their combined hardware tail fits. Other draws use conventional hardware rasterization.
// The triangles of the buckets that join the tail are named by their identifiers ([[VisibilityPass]]).
//
// With occlusion in the forward path, the second lists are rasterized the same way, after the
// second phase culled, by a second pass of its own dispatch and tail, which the second phase of
// the visibility pass draws. The instances of a second list take chunks after those of the first
// list, named by the identifiers of the second lists; a cluster of a second list, which the second
// phase also appends to the first list, takes the chunks of its place there.
//
// The visibility pass draws the buckets kept on the hardware, and the merge marks the pixels
// where they or the tails' triangles of buckets are nearest with the last payload, for which the
// classification reads the visibility texture. The depth pyramid of occlusion takes at each pixel
// the nearer of the hardware's depth and the 64-bit buffer's, which the visibility raster pass
// wrote before the first phase.
//
// The rasterization matches a Vulkan rasterizer: the same transform without fused multiplies,
// positions snapped to 8 bits of subpixel precision, pixel centers, the top-left rule. Depth
// interpolates the depth of the corners linearly over the screen, which may differ from the
// hardware's own plane evaluation in its last bits.
struct VisibilityRaster
{
    active:             bool                   // Whether the current frame rasterizes in software.
    chunks:             ElementArray           // Draw position of each chunk of the frame.
    work:               ElementArray           // Chunks of the opaque draws the software rasterization classifies,
    maskedWork:         ElementArray           // and of the masked draws.
    chunkWords:         Array!{u32}            // Staging of `chunks`.
    workWords:          Array!{u32}            // Staging of `work`,
    maskedWords:        Array!{u32}            // and of `maskedWork`.
    tailCapacity:       u64                    // Triangles of the chunks of `work` and of the first lists of the buckets.
    secondTailCapacity: u64                    // Triangles of the second lists of the buckets.
    bucketChunkCount:   u64                    // Chunks of the buckets.
    bucketChunk:        u32                    // First chunk of the buckets, after those of the CPU draws.
    buckets:            u32                    // Bucket records of the frame.
    meshTails:          Array!{u32}            // For each bucket of the frame, its list in the mesh tail plus one, zero for none ([[VisibilityDraw.meshTail]]).
    meshTailWords:      u64                    // Words of the lists of the mesh tail.
    smallPixels:        u32 = SmallPixels      // Pixel centers the boxes of the triangles of a chunk rasterized in software may hold on average.
    pipelines:          [4] PipelineHandle     // `shaders/visibilityraster.comp`: clear, draw, merge, then draw of the masked chunks.
    tails:              [2] PipelineHandle     // The hardware tail of the opaque triangles, then of the masked ones.
    depth:              PipelineHandle         // The depth of the buffer into the scene color.
    counting:           bool                   // Whether the frames count what they rasterize into `counters`.
    countedFrame:       bool                   // Whether the current frame recorded a counter buffer.
    countedMaterial:    u32 = NoMaterial       // Material record to measure, or all records.
    counters:           BufferHandle           // The counters of the last frame, in memory the CPU reads.
    counterEntry:       Descriptor
}

// What the software rasterization of a frame did with the chunks of one kind, over both phases.
struct VisibilityRasterBin
{
    computeClusters:  u32     // Chunks rasterized in compute,
    hardwareClusters: u32     // and those sent to the hardware tail whole.
    computeTriangles: u32     // Triangles rasterized in compute,
    computePixels:    u32     // and the pixels they cover, past the alpha test of a masked draw.
    clippedTriangles: u32     // Triangles of the tail that cross a plane of the view,
    clusterTriangles: u32     // that belong to a chunk sent to the hardware,
    wideTriangles:    u32     // and that are too wide for the edge functions of a chunk rasterized in compute.
    meshClusters:     u32     // Streamed clusters sent to the hardware whole that the mesh stages draw, among `hardwareClusters`.
}

// The counters of the software rasterization of a frame, `shaders/visibilityraster.comp`.
struct VisibilityRasterCounters
{
    opaque: VisibilityRasterBin
    masked: VisibilityRasterBin
}

// Coverage counters for the software visibility rasterizer.
public struct VisibilityRasterStats
{
    public
    {
        computeTriangles: u64     // Triangles rasterized in compute.
        computeSamples:   u64     // Pixel samples covered by those triangles, including overdraw.
        hardwareTail:     u64     // Triangles sent to the indexed hardware fallback by the compute pass.
    }
}

// The passes of the software rasterization of a view, which its recorders read.
struct VisibilityRasterPasses
{
    raster: VisibilityRasterPass
    second: VisibilityRasterPass     // The second lists of occlusion.
    merge:  VisibilityMergePass
    depth:  VisibilityDepthPass
}

impl VisibilityRaster
{
    // Triangles of a chunk.
    const ChunkTriangles = Shading.VisibilityChunkTriangles

    // Pixel centers the box of a triangle rasterized in software holds at most by default.
    const SmallPixels = 32_u32

    // Chunks the payload of a texel can name: the last names the surfaces the visibility texture
    // holds, those of the instances culled on the GPU.
    const MaxChunks = (1_u64 << 25) - 1

    // Invocations of a group of the compute passes.
    const GroupSize = Shading.RasterInvocations

    // Groups of one row of a dispatch, below the 65,535 every device takes.
    const RowGroups = Shading.RasterRowGroups

    // Bounds the hardware tail across CPU draws and both phases of the GPU buckets.
    const MaxTailTriangles = 1_u64 << 22

    // Words of a list of the mesh tail before its clusters: the arguments of its task draw, then
    // the count of its clusters (`shaders/visibilitydraws.glsl`).
    const MeshTailHeader = cast(u64, Shading.VisibilityDraw.MeshTailHeader)

    // Word of a list of the mesh tail where the count of its clusters lies.
    const MeshTailCount = cast(u64, Shading.VisibilityDraw.MeshTailCount)

    private const RasterSource       = #run shaderText(#include("shaders/visibilityraster.comp"))
    private const RasterFiles        = #run rasterFiles()
    private const TailVertexSource   = #run shaderText(#include("shaders/visibilitytail.vert"))
    private const TailFragmentSource = #run shaderText(#include("shaders/visibilitytail.frag"))
    const DepthSource                = #run shaderText(#include("shaders/visibilitydepth.frag"))
    private const DepthSwag          = #run kept(swagStage("copyVisibilityDepth", [SwagCommon, SwagDepthCopy, SwagVisibilityDraws, swagFile("visibilitydepth.swg", #include("shaders/visibilitydepth.swg"))]))
    private const MaterialSource     = #run shaderText(#include("../shaders/materialrecord.glsl"))
    const DrawsSource                = #run shaderText(#include("shaders/visibilitydraws.glsl"))
    private const FullScreenSource   = #run shaderText(#include("../shaders/fullscreen.vert"))

    // Returns the files of the software rasterization in Swag, which reads the surfaces as the forward passes do.
    private func rasterFiles()->string
    {
        var result: String
        result += SwagSurface
        result += ClusterPagePool.SwagFile
        result += SwagVisibilityDraws
        result += swagFile("visibilitygeometry.swg", #include("shaders/visibilitygeometry.swg"))
        result += swagFile("visibilityraster.swg", #include("shaders/visibilityraster.swg"))
        result += swagFile("visibilitytail.swg", #include("shaders/visibilitytail.swg"))
        return kept(result)
    }

    // The compute passes in Swag, in the order of `pipelines`.
    private const RasterSwags: [4] string = [#run kept(swagStage("clearRaster", [RasterFiles])),
                                             #run kept(swagStage("rasterizeChunk", [RasterFiles], [0])),
                                             #run kept(swagStage("mergeRaster", [RasterFiles])),
                                             #run kept(swagStage("rasterizeChunk", [RasterFiles], [1]))]

    // The stages of the hardware tail in Swag: of the opaque triangles, then of the masked ones.
    private const TailVertexSwags:   [2] string = [#run kept(swagStage("placeTail", [RasterFiles], [0])), #run kept(swagStage("placeTail", [RasterFiles], [1]))]
    private const TailFragmentSwags: [2] string = [#run kept(swagStage("identifyTail", [RasterFiles], [0])), #run kept(swagStage("identifyTail", [RasterFiles], [1]))]

    // Returns `body` after the shader header and draw declarations, with materials for the alpha test.
    func source(body: string, extensions: string = "", samplesMask = false)->String
    {
        var result = String.from("#version 450\n")
        result += extensions
        result += ClusterPagePool.Source
        if samplesMask
        {
            result += MaterialSource
        }

        result += DrawsSource
        result += Renderer.WindFieldSource
        result += Renderer.FrameRecordSource
        result += Renderer.DrawRecordSource
        result += "#define strictTransform visibilityTransform\n"
        result += Renderer.WindVertexSource
        result += body
        return result
    }

    // Starts the frame: no chunk yet.
    mtd beginFrame(active: bool)
    {
        .active = active
        .chunkWords.clear()
        .workWords.clear()
        .maskedWords.clear()
        .tailCapacity       = 0
        .secondTailCapacity = 0
        .bucketChunkCount   = 0
        .bucketChunk        = 0
        .buckets            = 0
        .meshTailWords      = 0
        .meshTails.clear()
    }

    // Adds the chunks of a bucket of `capacity` instances or clusters a list, of `chunks` chunks
    // each, after those of the CPU draws, and the room of the tail of its second list when
    // `second` is set; returns its first chunk, or `Swag.U32.Max` when the frame has no room for
    // them. A cluster of a second list takes the chunks of its place in the first list; the
    // instances of a second list take chunks after those of the first.
    mtd addBucketChunks(capacity, chunks: u32, clusters, second: bool)->u32
    {
        let listChunks = cast(u64, capacity) * chunks
        let count      = second and not clusters ? listChunks * 2 : listChunks
        let tail       = listChunks * ChunkTriangles
        let first      = .chunkWords.count + .bucketChunkCount
        if not count or
           first + count > MaxChunks or
           not .fitsTail(tail * (second ? 2 : 1))
        {
            return Swag.U32.Max
        }

        .bucketChunkCount += count
        .tailCapacity     += tail
        if second
        {
            .secondTailCapacity += tail
        }

        return cast(u32, first)
    }

    // Adds to the frame's mesh tail the list of a bucket of `capacity` clusters, whose clusters
    // sent to the hardware the mesh stages draw; returns its list plus one, which its record keeps.
    mtd addMeshTail(capacity: u32)->u32
    {
        let result = cast(u32, .meshTailWords + 1)
        .meshTailWords += MeshTailHeader + cast(u64, capacity) * 6
        return result
    }

    mtd const fitsTail(triangles: u64)->bool => .tailCapacity + .secondTailCapacity + triangles <= MaxTailTriangles

    // Returns the chunk after those of the CPU draws and the buckets laid out so far.
    mtd const nextChunk()->u32 => cast(u32, .chunkWords.count + .bucketChunkCount)

    // Adds `count` chunks of the draw at `position` of the visibility pass, of `triangles`
    // triangles, which the software rasterization classifies when `software` is set, among the
    // masked chunks when `masked` is set; returns its first chunk.
    mtd addChunks(position: u32, count: u32, triangles: u32, software, masked: bool)->u32
        where ends .chunkWords
        where ends .maskedWords
        where ends .workWords
    {
        let first = cast(u32, .chunkWords.count)
        for count
        {
            .chunkWords.add(position)
        }

        if software
        {
            let work = masked ? ref .maskedWords : ref .workWords
            for chunk in count
            {
                work.add(first + chunk)
            }

            .tailCapacity += triangles
        }

        return first
    }

    // Reports whether the software rasterization can draw the triangles of a draw of the visibility
    // resolve `key`: any opaque one, and a masked one whose alpha reads the first coordinate set
    // alone, without a vertex color.
    func rasterizes(key: ShaderKey)->bool
    {
        if key.alphaMode() != .Mask
        {
            return true
        }

        return not key.has(ShaderKey.VertexColorBit) and not (key.bits & (3_u64 << ShaderKey.TexCoordShift))
    }

    // Copies the chunk table and the work list to the GPU for a frame of `buckets` bucket records,
    // or turns the frame back to the hardware when its chunks do not fit in a payload.
    mtd write(device: IDevice, buckets: u32) fail
        where ends .chunkWords
        where ends .maskedWords
        where ends .workWords
    {
        if not .active
        {
            return
        }

        if .chunkWords.count > MaxChunks or (.workWords.isEmpty() and .maskedWords.isEmpty() and not .bucketChunkCount)
        {
            .active = false
            return
        }

        .bucketChunk = cast(u32, .chunkWords.count)
        .buckets     = buckets

        let range = device.features().maxStorageBufferBytes

        // Every word table is padded to a whole Vector4 for its descriptor.
        let words = Math.max(.chunkWords.count, Math.max(.workWords.count, .maskedWords.count))
        if (words + 3) / 4 > range / #sizeof(Vector4) or
           tailBytesOf(.tailCapacity, buckets, .meshTailWords) > range or
           (.secondTailCapacity and tailBytesOf(.secondTailCapacity, buckets, .meshTailWords) > range) or
           DispatchBytes > range
        {
            .active = false
            return
        }

        func upload(array: *ElementArray, device: IDevice, words: *Array!{u32}) fail
        {
            while words.count % 4 or words.isEmpty()
            {
                words.add(0)
            }

            let elements = Swag.makeSlice(cast([*] const Vector4, cast(*void, words.toSlice().buffer)), words.count / 4)
            try array.write(device, elements)
        }

        let workCount   = .workWords.count
        let maskedCount = .maskedWords.count
        try upload(ref .chunks, device, ref .chunkWords)
        try upload(ref .work, device, ref .workWords)
        try upload(ref .maskedWork, device, ref .maskedWords)
        .workWords.resize(workCount)
        .maskedWords.resize(maskedCount)
    }

    // Returns the counters of the last frame that counted, once its work is complete.
    mtd readCounters(device: IDevice)->VisibilityRasterCounters fail
    {
        if not .counters.isValid()
        {
            return {}
        }

        try device.invalidateBuffer(.counters, 0, #sizeof(VisibilityRasterCounters))
        let bytes = try device.mapBuffer(.counters)
        return deref cast(*const VisibilityRasterCounters, bytes.buffer)
    }

    // Returns the source of compute pipeline `index`: the clear, the rasterization, the merge,
    // then the rasterization of the masked chunks, which samples their maps with the gradients of
    // the pixel center.
    func computeSource(index: u32)->String
    {
        let modes: [4] string = ["#define VISIBILITY_RASTER_CLEAR\n",
                                 "#define VISIBILITY_RASTER_DRAW\n",
                                 "#define VISIBILITY_RASTER_MERGE\n",
                                 "#define VISIBILITY_RASTER_DRAW\n#define VISIBILITY_RASTER_MASKED\n"]
        var extensions: String
        if index == 1 or index == 3
        {
            extensions += "#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require\n"
            extensions += "#extension GL_EXT_shader_atomic_int64 : require\n"
        }

        if index == 3
        {
            extensions += "#define VISIBILITY_MASK_SAMPLE(map, uv, dx, dy, bias) textureGrad(map, uv, (dx) * exp2(bias), (dy) * exp2(bias))\n"
        }

        extensions += modes[index]
        return source(RasterSource, extensions, samplesMask: index == 3)
    }

    // Returns the stages of the hardware tail `index`: of the opaque triangles, then of the masked
    // ones, which sample their maps as the visibility pass does.
    func tailSources(index: u32)->{vertex: String, fragment: String}
    {
        if index == 0
        {
            return {source(TailVertexSource), source(TailFragmentSource)}
        }

        // The vertex stage samples nothing: only the fragment stage tests the alpha.
        const Masked = "#define VISIBILITY_TAIL_MASKED\n"
        const Sample = "#define VISIBILITY_TAIL_MASKED\n#define VISIBILITY_MASK_SAMPLE(map, uv, dx, dy, bias) texture(map, uv, bias)\n"
        return {source(TailVertexSource, Masked), source(TailFragmentSource, Sample, samplesMask: true)}
    }

    // Returns compute pipeline `index`, from its GLSL, which [[VisibilityRaster.computeSource]] returned.
    func computeDesc(index: u32, glsl: string)->ComputePipelineDesc
        where result from glsl
    {
        return {shaders: {glslCompute: glsl, swagCompute: RasterSwags[index], name: "visibilityraster.comp"},
                pushConstantBytes: cast(u32, #sizeof(Shading.VisibilityRasterPush))}
    }

    // Returns the pipeline of tail `index`, which draws both faces, as its fragments decide, into the
    // visibility texture, from its stages `vertex` and `fragment` in GLSL.
    func tailDesc(index: u32, vertex, fragment: string)->PipelineDesc
        where result from vertex or fragment
    {
        return {shaders: {vertex, fragment, swagVertex: TailVertexSwags[index], swagFragment: TailFragmentSwags[index], name: "visibilitytail"},
                cullMode: .None,
                attachments: {color: VisibilityPass.Format, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(Shading.VisibilityTailPush))}
    }

    // Returns the pipeline that writes the depth of the 64-bit buffer, from its fragment stage.
    func depthDesc(fragment: string)->PipelineDesc
    {
        return {shaders: {FullScreenSource, fragment, swagVertex: CoverScreenSwag, swagFragment: DepthSwag, name: "visibilitydepth.frag"},
                cullMode: .None,
                depthCompare: .Always,
                colorWrite: false,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(Shading.VisibilityDepthPush))}
    }

    // Starts building the pipelines on the shared task pool of `device`, when it can rasterize in
    // software, so that the first frame that does takes them built.
    func queuePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        let features = device.caps
        if not features.primitiveIds or
           not features.storageBuffers or
           not features.compute or
           not features.indirect or
           not features.fragmentInt64Atomics
        {
            return
        }

        for index in 4
        {
            let text = computeSource(cast(u32, index))
            device.prepareComputePipeline(computeDesc(cast(u32, index), text))
        }

        for index in 2
        {
            let stages = tailSources(cast(u32, index))
            device.preparePipeline(tailDesc(cast(u32, index), stages.vertex, stages.fragment))
        }

        let depthFragment = source(DepthSource)
        device.preparePipeline(depthDesc(depthFragment))
    }

    // Hardware rasterization remains available while these variants cook.
    mtd adoptPipelines(device: *VulkanDevice)
    {
        for index in 4 where not .pipelines[index].isValid()
        {
            let text = computeSource(cast(u32, index))
            .pipelines[index] = device.adoptCompute(computeDesc(cast(u32, index), text))
            if not .pipelines[index].isValid()
            {
                return
            }
        }

        for index in 2 where not .tails[index].isValid()
        {
            let stages = tailSources(cast(u32, index))
            .tails[index] = device.adoptGraphics(tailDesc(cast(u32, index), stages.vertex, stages.fragment))
            if not .tails[index].isValid()
            {
                return
            }
        }

        let fragment = source(DepthSource)
        .depth = device.adoptGraphics(depthDesc(fragment))
    }

    mtd const ready()->bool => .depth.isValid()

    // Creates the pipelines, once.
    mtd preparePipelines(device: IDevice) fail
    {
        if .depth.isValid()
        {
            return
        }

        defer #fail .release(device)
        for index in 4
        {
            let text = computeSource(cast(u32, index))
            .pipelines[index] = try device.createComputePipeline(computeDesc(cast(u32, index), text))
        }

        for index in 2
        {
            let stages = tailSources(cast(u32, index))
            .tails[index] = try device.createPipeline(tailDesc(cast(u32, index), stages.vertex, stages.fragment))
        }

        let depthFragment = source(DepthSource)
        .depth = try device.createPipeline(depthDesc(depthFragment))
    }

    // Releases the pipelines and the tables.
    mtd release(device: IDevice)
    {
        for ref pipeline in .pipelines
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        for ref pipeline in .tails
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        device.destroyPipeline(.depth)
        .depth = {}
        .chunks.release(device)
        .work.release(device)
        .maskedWork.release(device)
        .releaseCounters(device)
    }

    // Makes the frames count what they rasterize, or stop counting.
    mtd setCounting(device: IDevice, counting: bool, material: u32 = NoMaterial) fail
    {
        if not counting
        {
            .counting = false
            .releaseCounters(device)
            return
        }

        if not .counters.isValid()
        {
            let bytes = cast(u64, #sizeof(VisibilityRasterCounters))
            .counters     = try device.createBuffer({size: bytes, usage: .Storage, memory: .Readback}, [])
            .counterEntry = catch device.createBufferDescriptor(.counters, 0, 0) orelse Descriptor{}
            if not .counterEntry.isValid()
            {
                .releaseCounters(device)
                fail Swag.SystemError{"the device cannot describe the counters of the software rasterization"}
            }
        }

        .counting = true
        .countedMaterial = material
    }

    // Releases the counters.
    mtd releaseCounters(device: IDevice)
    {
        device.destroyDescriptor(.counterEntry)
        if .counters.isValid()
        {
            device.destroyBuffer(.counters)
        }

        .counters     = {}
        .counterEntry = {}
    }
}

public impl Renderer
{
    // Enables coverage counters for the primary view's software visibility rasterizer.
    //
    // Pass an uploaded material index to count its draws, or `NoMaterial` to count all draws.
    // Configure the counters between frames. Call before rendering the frame to measure.
    mtd setVisibilityRasterCounting(enabled: bool, material: u32 = NoMaterial) fail
    {
        if enabled and material != NoMaterial and material >= .materials.count
        {
            fail Errors.BadParameterError{"visibility raster counting needs an uploaded material index"}
        }

        .finishFrames()
        if not enabled and .visibilityRaster.counting
        {
            try .frames.waitIdle(.device)
        }

        try .visibilityRaster.setCounting(.device, enabled, material)
        .visibilityRaster.countedFrame = false
    }

    // Reads the last primary frame's software raster counters, waiting for its GPU work.
    //
    // Returns zero until a frame counts after configuration, or when the frame uses conventional rasterization.
    // Use this for diagnostics between frames. The counters exclude draws the compute pass
    // never considered and clusters sent directly to the hardware mesh stages.
    mtd visibilityRasterStats()->VisibilityRasterStats fail
    {
        .finishFrames()
        if not .visibilityRaster.countedFrame
        {
            return {}
        }

        try .frames.waitIdle(.device)
        let counts = try .visibilityRaster.readCounters(.device)
        var result: VisibilityRasterStats
        for bin in [counts.opaque, counts.masked]
        {
            result.computeTriangles += bin.computeTriangles
            result.computeSamples   += bin.computePixels
            result.hardwareTail     += cast(u64, bin.clippedTriangles) + bin.clusterTriangles + bin.wideTriangles
        }

        return result
    }
}

// Bytes of the arguments of the dispatches of the opaque and of the masked buckets.
const DispatchBytes = 8 * #sizeof(u32)

// Returns the word of the lists of the mesh tail in a hardware tail of `capacity` triangles in a
// frame of `buckets` bucket records: past the arguments of its two draws, its entries, then the
// first group of each bucket and their end in each dispatch (`shaders/visibilitydraws.glsl`).
func meshTailBase(capacity: u64, buckets: u32)->u64 => 8 + capacity + 2 * (cast(u64, buckets) + 1)

// Returns the bytes of a hardware tail of `capacity` triangles in a frame of `buckets` bucket
// records and `meshWords` words of lists of the mesh tail.
func tailBytesOf(capacity: u64, buckets: u32, meshWords: u64)->u64 => (meshTailBase(capacity, buckets) + meshWords) * #sizeof(u32)

// Returns the groups of a dispatch of `groups` groups, in rows of [[VisibilityRaster.RowGroups]].
private func dispatchGroups(groups: u32)->{x: u32, y: u32}
{
    let x = Math.clamp(groups, 1, VisibilityRaster.RowGroups)
    return {x, (groups + x - 1) / x}
}

// The compute pass that empties the 64-bit visibility buffer and the hardware tail, then
// classifies and rasterizes the triangles of the software-rasterized draws ([[VisibilityRaster]]).
struct VisibilityRasterPass
{
    pipelines:   [3] PipelineHandle     // The clear, the rasterization, then that of the masked chunks.
    frame:       FrameRecord
    texels:      GraphResource
    tail:        GraphResource
    dispatch:    GraphResource
    counters:    BufferHandle     // The counters, when the frame counts.
    constants:   Shading.VisibilityRasterPush
    maskedWork:  u32      // Buffer table entry of the masked chunks of the CPU draws,
    maskedCount: u32      // and their number.
    second:      bool     // Whether it rasterizes the second lists of the buckets alone, into its own tail.
}

impl IRenderPass for VisibilityRasterPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.frameRecord = graph.writeRecord(commands, .frame)
        constants.texels      = graph.bufferDescriptor(.texels).index
        constants.tail        = graph.bufferDescriptor(.tail).index
        constants.dispatch    = graph.bufferDescriptor(.dispatch).index

        // The second lists need their tail and dispatch laid out, the buffer being already drawn.
        let pixelCount = constants.width * constants.height
        var pixels     = dispatchGroups((pixelCount + VisibilityRaster.GroupSize - 1) / VisibilityRaster.GroupSize)
        if .second
        {
            pixels.x = 1
            pixels.y = 1
        }

        constants.rowGroups      = pixels.x
        constants.bucketDispatch = .second ? 2 : 0
        commands.setPipeline(.pipelines[0])
        commands.setPushConstants(constants)
        commands.dispatch(pixels.x, pixels.y)

        var buffers: [3] BufferHandle = [graph.buffer(.texels), graph.buffer(.tail), .counters]
        for buffer in buffers where buffer.isValid()
        {
            var barrier = Barrier.ofBuffer(buffer, .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }

        let dispatch = graph.buffer(.dispatch)
        var indirect = Barrier.ofBuffer(dispatch, .ShaderWrite, .IndirectArgument)
        indirect.beforeStages = .Compute
        commands.barrier(indirect)

        // The opaque chunks, then the masked ones through their own pipeline: those of the CPU
        // draws, then those of the instances and clusters of the software buckets, as many as the
        // clear counted.
        for kind in 2
        {
            commands.setPipeline(.pipelines[1 + kind])
            let count = kind ? .maskedCount : .constants.workCount
            if not .second and count
            {
                let chunks = dispatchGroups(count)
                constants.work           = kind ? .maskedWork : .constants.work
                constants.workCount      = count
                constants.rowGroups      = chunks.x
                constants.bucketDispatch = 0
                commands.setPushConstants(constants)
                commands.dispatch(chunks.x, chunks.y)
            }

            if constants.buckets
            {
                constants.bucketDispatch = .second ? 2 : 1
                commands.setPushConstants(constants)
                commands.dispatchIndirect(dispatch, cast(u64, kind) * 4 * #sizeof(u32))
            }
        }

        // The graph holds the dispatch arguments as written by this pass: give them back in that
        // state, so that the next barrier of the graph starts from it.
        var written = Barrier.ofBuffer(dispatch, .IndirectArgument, .ShaderWrite)
        written.afterStages = .Compute
        commands.barrier(written)
    }
}

// The compute pass that brings the surfaces the visibility pass drew into the 64-bit visibility
// buffer where they lie nearer than the rasterized ones ([[VisibilityRaster]]).
struct VisibilityMergePass
{
    pipeline:  PipelineHandle
    target:    GraphResource     // The visibility texture and its depth.
    texels:    GraphResource
    constants: Shading.VisibilityRasterPush
}

impl IRenderPass for VisibilityMergePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        constants.target = graph.textureDescriptor(.target).index
        constants.depth  = graph.depthDescriptor(.target).index
        constants.texels = graph.bufferDescriptor(.texels).index
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        let rowGroups = (constants.width + VisibilityRaster.GroupSize - 1) / VisibilityRaster.GroupSize
        commands.dispatch(rowGroups, constants.height)
    }
}

// Writes the depth of the 64-bit visibility buffer into the depth image of a single-sampled
// scene color, in place of the depth copy of the visibility texture ([[VisibilityRaster]]).
struct VisibilityDepthPass
{
    pipeline: PipelineHandle
    texels:   GraphResource
    width:    u32
    color:    GraphResource     // Scene color whose depth it writes, which it clears.
}

impl IRenderPass for VisibilityDepthPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.color), {0, 0, 0, 0})
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.VisibilityDepthPush{graph.bufferDescriptor(.texels).index, .width})
        commands.draw(3)
        commands.endPass()
    }
}

// Records the hardware tail of the frame, or of the second phase of occlusion when `second` is
// set, into the visibility pass: one indirect draw of the opaque triangles the software
// rasterization left to the hardware, then one of the masked ones, which test their alpha; then,
// for each bucket of clusters with a list in the mesh tail, one indirect draw of its mesh
// pipeline of the visibility pass over the clusters it sent to the hardware whole.
func recordVisibilityTail(renderer: *const Renderer,
                          graph: *const RenderGraph,
                          commands: *CommandList,
                          frameRecord: u32,
                          tail: GraphResource,
                          second: bool)
    where ends commands.commands
{
    let draws     = ref renderer.recordedDraws
    let raster    = ref renderer.visibilityRaster
    let constants = Shading.VisibilityTailPush{frameRecord,
                                               draws.constants.drawTable,
                                               draws.visibilityDraws,
                                               draws.visibilityChunks,
                                               graph.bufferDescriptor(tail).index,
                                               cast(u32, draws.keys.count),
                                               draws.culled.entry,
                                               raster.buckets,
                                               raster.bucketChunk,
                                               draws.culled.entries,
                                               draws.constants.materialTable,
                                               cast(u32, second ? raster.secondTailCapacity : raster.tailCapacity)}
    for pipeline, kind in raster.tails
    {
        commands.setPipeline(pipeline)
        commands.setPushConstants(constants)
        commands.drawIndirect(graph.buffer(tail), cast(u64, kind) * 4 * #sizeof(u32), 1)
    }

    // The task stage reads the clusters of a list as those of a bucket of the cut
    // ([[recordCutClusters]]): their count, their indexed arguments and their instance slots.
    let capacity = second ? raster.secondTailCapacity : raster.tailCapacity
    let base     = meshTailBase(capacity, raster.buckets)
    var forward  = draws.constants
    forward.frameRecord  = frameRecord
    forward.drawSlots    = 0
    forward.levelFade    = 0
    forward.casterOffset = 0
    for bucket, index in draws.culled.buckets
    {
        let list = index < raster.meshTails.count ? raster.meshTails[index] : 0
        if not list or not (second ? bucket.secondSoftware : bucket.software)
        {
            continue
        }

        let gpu   = ref renderer.primitives[bucket.primitive]
        let first = base + list - 1
        var push  = MeshForwardConstants{forward: forward}
        push.forward.materialIndex  = gpu.material
        push.forward.drawIndex      = cast(u32, first + VisibilityRaster.MeshTailHeader + cast(u64, bucket.capacity) * 5)
        push.forward.visibilityDraw = cast(u32, draws.keys.count) + bucket.entry
        push.clusters               = [constants.tail, cast(u32, first + VisibilityRaster.MeshTailHeader), bucket.capacity, cast(u32, first + VisibilityRaster.MeshTailCount)]
        push.cut                    = [bucket.meshBuffers[0], bucket.meshBuffers[1], bucket.meshBuffers[2], gpu.extraStride / cast(u32, #sizeof(f32))]
        renderer.meshPipelines.bind(commands, bucket.meshVisibility)
        commands.setPushConstants(push)
        commands.drawMeshTasksIndirect(graph.buffer(tail), first * #sizeof(u32), 1)
    }
}

impl Renderer
{
    // Reports whether frames of `settings` through the visibility buffer rasterize their small
    // triangles in software: compute, indirect draws and 64-bit buffer atomics.
    mtd const softwareRasterFor(settings: *const RenderSettings)->bool
    {
        let features = .device.features()
        return settings.softwareRaster and
               .visibilityBufferFor(settings) and
               (not .deferredPipelines or .visibilityRaster.ready()) and
               features.compute and
               features.indirect and
               features.fragmentInt64Atomics and
               features.maxPushConstantBytes >= #sizeof(VisibilityResolveConstants)
    }

    // Declares, before the visibility pass, the compute pass that empties the 64-bit buffer and
    // rasterizes the small triangles of a frame of `width` by `height` pixels; returns the buffers
    // of the frame, none when the frame does not rasterize in software.
    mtd declareVisibilityRaster(graph: *RenderGraph,
                                recorders: *Array!{IRenderPass},
                                passes: *VisibilityRasterPasses,
                                frame: FrameRecord,
                                culled: GraphResource,
                                inputTextures: [..] const GraphResource,
                                width,
                                height: u32)->VisibilityRasterFrame fail
        where recorders keeps passes
        where ends graph
        where ends recorders
    {
        let raster = ref .visibilityRaster
        if not raster.active
        {
            return {}
        }

        try raster.preparePipelines(.device)
        var result: VisibilityRasterFrame
        result.width = width
        let texelBytes = cast(u64, width) * height * #sizeof(u64)
        let tailBytes  = tailBytesOf(raster.tailCapacity, raster.buckets, raster.meshTailWords)
        result.texels   = graph.createBuffer("visibility texels", {size: texelBytes, usage: .Storage})
        result.tail     = graph.createBuffer("visibility tail", {size: tailBytes, usage: .Storage | .Indirect})
        result.dispatch = graph.createBuffer("visibility raster dispatch", {size: DispatchBytes, usage: .Storage | .Indirect})

        with ref passes.raster
        {
            .pipelines   = [raster.pipelines[0], raster.pipelines[1], raster.pipelines[3]]
            .frame       = frame
            .texels      = result.texels
            .tail        = result.tail
            .dispatch    = result.dispatch
            .counters    = raster.counting ? raster.counters : BufferHandle{}
            .maskedWork  = raster.maskedWork.descriptor.index
            .maskedCount = cast(u32, raster.maskedWords.count)
            .constants   = {drawTable: me.drawTable().buffer.descriptor.index,
                            draws: me.visibilityDraws.descriptor.index,
                            chunks: raster.chunks.descriptor.index,
                            work: raster.work.descriptor.index,
                            width: width,
                            height: height,
                            workCount: cast(u32, raster.workWords.count),
                            smallPixels: raster.smallPixels,
                            culledIds: cast(u32, me.drawKeys.count),
                            culled: raster.buckets ? me.gpuCulling.captured().entry : 0,
                            buckets: raster.buckets,
                            tailCapacity: cast(u32, raster.tailCapacity),
                            materialTable: me.materialBuffers[me.drawTableSlot].descriptor.index,
                            counters: raster.counting ? raster.counterEntry.index : 0,
                            countedMaterial: raster.countedMaterial}
        }

        let pass = graph.addPass("visibility raster", .Compute)
        readCulledDraws(graph, pass, culled)
        readViewTextures(graph, pass, inputTextures)
        graph.write(pass, result.texels)
        graph.write(pass, result.tail)
        graph.write(pass, result.dispatch)
        recorders.add(ref passes.raster)
        raster.countedFrame = passes.raster.counters.isValid()
        return result
    }

    // Declares, after the second phase of occlusion culled, the compute pass that rasterizes the
    // second lists of the software buckets into the 64-bit buffer of `raster`; returns their
    // hardware tail, which the second phase of the visibility pass draws, none when the frame
    // rasterizes no second list.
    mtd declareVisibilitySecondRaster(graph: *RenderGraph,
                                      recorders: *Array!{IRenderPass},
                                      passes: *VisibilityRasterPasses,
                                      culled: GraphResource,
                                      raster: VisibilityRasterFrame,
                                      inputTextures: [..] const GraphResource)->GraphResource fail
        where recorders keeps passes
        where ends graph
        where ends recorders
    {
        let software = ref .visibilityRaster
        if not raster.isValid() or not software.secondTailCapacity
        {
            return {}
        }

        let tailBytes = tailBytesOf(software.secondTailCapacity, software.buckets, software.meshTailWords)
        let tail      = graph.createBuffer("visibility tail, second phase", {size: tailBytes, usage: .Storage | .Indirect})
        let dispatch  = graph.createBuffer("visibility raster dispatch, second phase", {size: DispatchBytes, usage: .Storage | .Indirect})
        passes.second          = passes.raster
        passes.second.second   = true
        passes.second.tail     = tail
        passes.second.dispatch = dispatch
        passes.second.constants.tailCapacity = cast(u32, software.secondTailCapacity)

        let pass = graph.addPass("visibility raster, second phase", .Compute)
        readCulledDraws(graph, pass, culled)
        readViewTextures(graph, pass, inputTextures)
        graph.read(pass, raster.texels)
        graph.write(pass, raster.texels)
        graph.write(pass, tail)
        graph.write(pass, dispatch)
        recorders.add(ref passes.second)
        return tail
    }

    // Declares, after the visibility pass that drew into `target`, the compute pass that merges
    // its surfaces into the 64-bit buffer of `raster`.
    mtd declareVisibilityMerge(graph: *RenderGraph,
                               recorders: *Array!{IRenderPass},
                               passes: *VisibilityRasterPasses,
                               target: GraphResource,
                               raster: VisibilityRasterFrame)
        where recorders keeps passes
        where ends graph
        where ends recorders
    {
        with ref passes.merge
        {
            .pipeline  = me.visibilityRaster.pipelines[2]
            .target    = target
            .texels    = raster.texels
            .constants = {draws: me.visibilityDraws.descriptor.index,
                          width: raster.width,
                          height: passes.raster.constants.height,
                          culledIds: cast(u32, me.drawKeys.count)}
        }

        let pass = graph.addPass("visibility merge", .Compute)
        graph.read(pass, target)
        graph.use(pass, target, .DepthRead)
        graph.write(pass, raster.texels)
        recorders.add(ref passes.merge)
    }

    // Declares the pass that writes the depth of the 64-bit buffer of `raster` into `sceneColor`,
    // in place of a depth prepass; returns the recorder to add.
    mtd declareVisibilityDepth(graph: *RenderGraph,
                               passes: *VisibilityRasterPasses,
                               raster: VisibilityRasterFrame,
                               sceneColor: GraphResource)->*VisibilityDepthPass
        where result from passes
        where ends graph
    {
        passes.depth = VisibilityDepthPass{.visibilityRaster.depth, raster.texels, raster.width, sceneColor}
        let pass = graph.addPass("depth copy")
        graph.read(pass, raster.texels)
        graph.write(pass, sceneColor)
        return ref passes.depth
    }
}

// Declares that the visibility pass `pass` draws the hardware tail of `raster`, when the frame
// rasterizes in software.
func readVisibilityTail(graph: *RenderGraph, pass: GraphPass, raster: VisibilityRasterFrame)
    where ends graph
{
    if raster.isValid()
    {
        graph.use(pass, raster.tail, .IndirectArgument)
        graph.read(pass, raster.tail)
    }
}
