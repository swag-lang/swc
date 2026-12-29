#global internal

using Core, Core.Math

// A vertex buffer bound to a slot of a command list.
struct CpuVertexSlot
{
    bound:  bool
    buffer: u64     // Id of the handle of the buffer.
    offset: u64
    stride: u32
}

// One image of one level and layer of a texture, as the rasterizer draws into it.
//
// The attachment reads and writes through the texture, so the conversion to the format of the
// texels (rounding to nearest even, sRGB encoding by tables) is the one of SoftGpu.
struct CpuAttachment
{
    texture: maybe *SoftGpu.Image.Texture
    level:   u32
    layer:   u32
}

impl SoftGpu.IAttachment for CpuAttachment
{
    mtd impl width()->u32   => (unwrap .texture).levelWidth(.level)
    mtd impl height()->u32  => (unwrap .texture).levelHeight(.level)
    mtd impl samples()->u32 => (unwrap .texture).samples

    mtd impl formatClass()->SoftGpu.AttachmentFormat
    {
        switch (unwrap .texture).format
        {
        case .Rgba8, .R8:         return .Unorm8
        case .Rgba8Srgb:          return .Srgb8
        case .Rgb10A2:            return .Unorm10
        case .Rgba16Float, .Rg16Float, .R16Float: return .Float16
        case .Rg11B10Float:       return .Packed
        case .R32Uint, .Rg32Uint: return .Uint32
        default:                  return .Float32
        }
    }

    mtd impl loadFloat(x, y, sample: u32)->Vector4 => (unwrap .texture).fetchFloat(cast(s32, x), cast(s32, y), 0, .level, .layer, sample)
    mtd impl storeFloat(x, y, sample: u32, value: Vector4) { (unwrap .texture).storeFloat(cast(s32, x), cast(s32, y), 0, .level, .layer, sample, value) }
    mtd impl loadUint(x, y, sample: u32)->[4] u32 => (unwrap .texture).fetchUint(cast(s32, x), cast(s32, y), 0, .level, .layer, sample)
    mtd impl storeUint(x, y, sample: u32, value: [4] u32) { (unwrap .texture).storeUint(cast(s32, x), cast(s32, y), 0, .level, .layer, sample, value) }
    mtd impl loadDepth(x, y, sample: u32)->f32 => (unwrap .texture).fetchFloat(cast(s32, x), cast(s32, y), 0, .level, .layer, sample).x
    mtd impl storeDepth(x, y, sample: u32, value: f32) { (unwrap .texture).storeFloat(cast(s32, x), cast(s32, y), 0, .level, .layer, sample, {value, 0, 0, 0}) }
    mtd impl loadStencil(_, _, _: u32)->u8 => 0
    mtd impl storeStencil(_, _, _: u32, _: u8) {}
}

// The pass a command list is drawing into.
struct CpuPass
{
    active:     bool
    target:     u64     // Id of the handle of the target a multisampled pass resolves, zero for none.
    width:      u32     // Size of the images drawn into.
    height:     u32
    samples:    u32
    colorCount: u32
    region:     PassRegion     // Viewport in attachment coordinates.
    scissor:    PassRegion     // Rectangle its draws may write.
    area:       PassRegion     // Render area selected at the start of the pass.
    colors:     [MaxColorImages] CpuAttachment
    depth:      CpuAttachment
    hasDepth:   bool
}

// Shades the quads of a draw with the fragment stage of a pipeline.
struct CpuFragmentRunner
{
    module:       *SoftGpu.Spirv.Module
    entry:        *const SoftGpu.Spirv.EntryPoint
    bindings:     SoftGpu.Spirv.IBindings
    quad:         SoftGpu.Spirv.FragmentQuad
    count:        u32     // Varying locations the shader reads.
    shaded:       maybe *SoftGpu.FragmentQuad     // The quad being shaded, whose primitive interpolates the varyings.
    primitiveIds: [..] const u32 = []             // The primitive ids that a mesh stage gave, empty for a vertex stage.
}

impl SoftGpu.Spirv.IInterpolator for CpuFragmentRunner
{
    mtd impl sampleCount()->u32 => (unwrap .shaded).sampleCount()
    mtd impl atCentroid(lane, location: u32)->Vector4          => (unwrap .shaded).atCentroid(location, lane)
    mtd impl atSample(lane, location, sample: u32)->Vector4    => (unwrap .shaded).atSample(location, lane, sample)
    mtd impl atOffset(lane, location: u32, x, y: f32)->Vector4 => (unwrap .shaded).atOffset(location, lane, x, y)
}

impl SoftGpu.IFragmentRunner for CpuFragmentRunner
{
    mtd impl shade(quad: *SoftGpu.FragmentQuad, result: *SoftGpu.FragmentResult)
    {
        let count = Math.min(.count, cast(u32, SoftGpu.Raster.MaxVaryings))
        for lane in 4
        {
            let from = ref quad.lanes[lane]
            let into = ref .quad.inputs[lane]
            for location in count
            {
                let value = from.varyings[location]
                into.varyings[location * 4 + 0] = cast #bit (u32, value.x)
                into.varyings[location * 4 + 1] = cast #bit (u32, value.y)
                into.varyings[location * 4 + 2] = cast #bit (u32, value.z)
                into.varyings[location * 4 + 3] = cast #bit (u32, value.w)
            }

            into.fragCoord[0]  = from.fragCoord.x
            into.fragCoord[1]  = from.fragCoord.y
            into.fragCoord[2]  = from.fragCoord.z
            into.fragCoord[3]  = from.fragCoord.w
            into.frontFacing   = from.frontFacing
            into.helper        = not from.active
            into.primitiveId   = .primitiveIds.count ? .primitiveIds[quad.primitiveId] : quad.primitiveId
            into.layer         = quad.layer
            into.viewportIndex = quad.viewportIndex
            into.sampleId      = quad.sampleId
            into.sampleMask    = from.sampleMaskIn
        }

        .shaded = quad
        .quad.interpolator = me
        .module.runFragmentQuad(.entry, .bindings, ref .quad)

        for lane in 4
        {
            let from = ref .quad.outputs[lane]
            let into = ref result.lanes[lane]
            into.discarded = from.discarded
            if from.writesDepth
            {
                into.writesDepth = true
                into.depth       = from.depth
            }

            if from.writesSampleMask
            {
                into.sampleMask = from.sampleMask
            }

            for location in SoftGpu.Raster.MaxColorOutputs
            {
                let first = location * 4
                into.colorsUint[location] = [from.colors[first], from.colors[first + 1], from.colors[first + 2], from.colors[first + 3]]
                into.colors[location]     = {cast #bit (f32, from.colors[first]), cast #bit (f32, from.colors[first + 1]),
                                             cast #bit (f32, from.colors[first + 2]), cast #bit (f32, from.colors[first + 3])}
            }
        }
    }
}

// Most threads a draw or a dispatch is shared between, each with a module of its own.
const CpuMaxParts = 8_u32

// Blocks of work a thread takes, one after the other, from the blocks it is dealt: more than one, so
// that where the work is thick it is not all given to the same thread.
const CpuBlocksPerPart = 4_u32

// Most blocks a draw or a dispatch is cut into.
const CpuMaxBlocks = CpuMaxParts * CpuBlocksPerPart

// Fewest invocations a dispatch runs, by count, before its groups are shared between threads.
const CpuMinParallelInvocations = 256_u64

// Fewest vertices a draw shades, by count, before they are shared between threads.
const CpuMinParallelVertices = 128_u64

// Fewest rows of a band.
const CpuMinBandRows = 8_u32

// Fewest pixels a draw covers, by estimate, before its bands are shaded at the same time.
const CpuMinParallelPixels = 512_f32

// Returns the number of threads a draw or a dispatch is shared between: the workers of the pool and
// the thread that waits.
func cpuParts()->u32 => Math.min(CpuMaxParts, Swag.workerCount() + 1)

// Decodes `words` again into modules until there are `wanted` of them: a module runs one entry
// point at a time, so each part that runs at the same time as another needs its own.
func fillModules(modules: *Array!{SoftGpu.Spirv.Module}, words: [..] const u32, wanted: u64, checked: bool) fail
    where ends modules
{
    while modules.count < wanted
    {
        let at = modules.count
        modules.resize(at + 1)
        modules[at] = try SoftGpu.Spirv.Module.parse(words, checked)
    }
}

// A dispatch cut into blocks of consecutive groups, which run at the same time.
//
// Thread `part` runs the blocks `part`, `part + parts`, and so on, each with the module of that
// thread.
struct CpuSplitDispatch
{
    pipeline: *CpuPipeline
    bindings: SoftGpu.Spirv.IBindings
    groups:   [3] u32
    total:    u64
    blocks:   u32
    parts:    u32
}

impl CpuSplitDispatch
{
    // Runs the blocks of the thread `part`.
    func runPart(job: *CpuSplitDispatch, part: u32)
    {
        let module = part ? ref job.pipeline.compiledCopies[part - 1] : ref job.pipeline.compiled
        var block  = part
        while block < job.blocks
        {
            let first = job.total * block / job.blocks
            let end   = job.total * (block + 1) / job.blocks
            if first < end
            {
                module.runComputeRange(ref module.entryPoints[job.pipeline.compiledEntry], job.bindings, job.groups, first, end - first)
            }

            block += job.parts
        }
    }
}

// The vertices of a draw, shared between threads: thread `part` runs one run of them.
struct CpuVertexJob
{
    encoder:    *CpuEncoder
    shaded:     [..] const u32
    baseVertex: s32
    instance:   u32
    bindings:   SoftGpu.Spirv.IBindings
    output:     [*] SoftGpu.VertexOutput
    pipeline:   *CpuPipeline
    parts:      u32
}

impl CpuVertexJob
{
    // Runs the vertices of the thread `part`, with the module of that thread.
    func runPart(job: *CpuVertexJob, part: u32) fail
    {
        let module = part ? ref job.pipeline.vertexCopies[part - 1] : ref job.pipeline.vertex
        let first  = job.shaded.count * part / job.parts
        let end    = job.shaded.count * (part + 1) / job.parts
        for slot in first until end
        {
            job.output[slot] = try job.encoder.runVertex(job.shaded[slot], job.baseVertex, job.instance, job.bindings, module)
        }
    }
}

// A draw cut into bands of rows, which are shaded at the same time.
//
// A pixel is shaded from the primitive alone, and the quads sit on the even rows of the window, so
// a band that starts on an even row gives each of its pixels the value the whole draw gives it.
struct CpuBandDraw
{
    state:       SoftGpu.RasterState
    vertices:    [..] const SoftGpu.VertexOutput
    indices:     [..] const u32
    attachments: *const SoftGpu.Attachments
    bindings:    SoftGpu.Spirv.IBindings
    pipeline:    *CpuPipeline
    firstRow:    s32     // First row of the draw, and the row after the last.
    endRow:      s32
    bandRows:    s32     // Rows of a band, even.
    bands:       u32
    parts:       u32      // Threads the bands are dealt to.
    lists:       [CpuMaxBlocks] Array!{u32}     // The indices of the triangles each band needs, when `binned`.
    binned:      bool     // Whether each band draws only the triangles of its list.
}

impl CpuBandDraw
{
    // Shades the bands of the thread `part`, with the module of that thread.
    func runPart(job: *CpuBandDraw, part: u32) fail
    {
        let module = part ? ref job.pipeline.fragmentCopies[part - 1] : ref job.pipeline.fragment
        var band   = part
        while band < job.bands
        {
            try CpuBandDraw.drawBand(job, band, module)
            band += job.parts
        }
    }

    // Shades the band `band`.
    func drawBand(job: *CpuBandDraw, band: u32, module: *SoftGpu.Spirv.Module) fail
    {
        let top    = band ? Math.min((job.firstRow + cast(s32, band) * job.bandRows + 1) & ~1, job.endRow) : job.firstRow
        let bottom = band + 1 == job.bands ? job.endRow : Math.min((job.firstRow + cast(s32, band + 1) * job.bandRows + 1) & ~1, job.endRow)
        if top >= bottom
        {
            return
        }

        var state = job.state
        state.scissor.y      = top
        state.scissor.height = cast(u32, bottom - top)
        var runner = CpuFragmentRunner{module: module, entry: ref module.entryPoints[job.pipeline.fragmentEntry],
                                       bindings: job.bindings, count: job.pipeline.varyingCount, primitiveIds: job.pipeline.primitiveIds.toSlice()}
        if job.binned
        {
            if job.lists[band].count
            {
                try SoftGpu.Raster.drawIndexed(ref state, job.vertices, job.lists[band].toSlice(), job.attachments, cast(SoftGpu.IFragmentRunner, ref runner))
            }

            return
        }

        try SoftGpu.Raster.drawIndexed(ref state, job.vertices, job.indices, job.attachments, cast(SoftGpu.IFragmentRunner, ref runner))
    }

    // Gives each band the triangles whose rows reach it, in their order.
    //
    // A triangle whose vertices are all in front of the eye covers only rows between its highest and
    // lowest vertex, whatever the clipper does to it, so the margin of two rows only has to hold the
    // rounding of the vertices. Any other triangle goes to every band.
    mtd bin()
    {
        let height = .state.viewport.height
        let top    = .state.viewport.y
        var tops: [CpuMaxBlocks + 1] s32
        for band in .bands
        {
            tops[band] = band ? Math.min((.firstRow + cast(s32, band) * .bandRows + 1) & ~1, .endRow) : .firstRow
        }

        tops[.bands] = .endRow
        var at = 0_u64
        while at + 2 < .indices.count
        {
            var low  = Swag.S32.Min
            var high = Swag.S32.Max
            let a    = .vertices[.indices[at]].position
            let b    = .vertices[.indices[at + 1]].position
            let c    = .vertices[.indices[at + 2]].position
            if a.w > 0.0001 and b.w > 0.0001 and c.w > 0.0001
            {
                let ya      = Math.mulAdd(a.y / a.w * 0.5 + 0.5, height, top)
                let yb      = Math.mulAdd(b.y / b.w * 0.5 + 0.5, height, top)
                let yc      = Math.mulAdd(c.y / c.w * 0.5 + 0.5, height, top)
                let lowest  = Math.min(ya, yb, yc)
                let highest = Math.max(ya, yb, yc)
                if lowest >= -1.0e6 and highest <= 1.0e6
                {
                    low  = cast(s32, lowest) - 2
                    high = cast(s32, highest) + 2
                }
            }

            for band in .bands
            {
                if high >= tops[band] and low < tops[band + 1]
                {
                    .lists[band].add(.indices[at])
                    .lists[band].add(.indices[at + 1])
                    .lists[band].add(.indices[at + 2])
                }
            }

            at += 3
        }
    }
}

// Runs the commands of one [[Gpu.CommandList]] on a [[Gpu.CpuDevice]], one after the other.
//
// This file is where the device meets the interpreter and the rasterizer of SoftGpu: a dispatch is
// `Module.runCompute`, the vertex stage of a draw is `Module.runVertex` for each vertex, its
// primitives are `Raster.drawIndexed`, and the fragment stage runs through the
// [[Gpu.CpuFragmentRunner]] the rasterizer calls. Clears, copies, mip levels, the resolve of
// the samples of a target and the queries need none of them and run here.
struct CpuEncoder
{
    device:       *CpuDevice
    list:         *const CommandList
    pass:         CpuPass
    pipeline:     maybe *CpuPipeline
    slots:        [MaxVertexSlots] CpuVertexSlot
    indexBuffer:  u64
    indexOffset:  u64
    indexFormat:  IndexFormat
    push:         [MaxPushConstantBytes] u8
    pushSize:     u32
    resumedBegin: u64 = Swag.U64.Max     // Command that begins the pass the list resumes.
    suspendedEnd: u64 = Swag.U64.Max     // Command that ends the pass the list suspends.
}

impl CpuEncoder
{
    // Checks that every handle the commands name belongs to the device and that every command is
    // one the device runs, before any of them runs.
    mtd validate() fail
    {
        let device = .device
        for command in .list.commands
        {
            switch command.kind
            {
            case .BeginPass:
                discard try device.target(command.target)

            case .BeginTexturePass, .BeginDepthPass:
                discard try device.texture(command.texture)
                if command.target.isValid()
                {
                    discard try device.target(command.target)
                }

            case .SetPipeline:
                discard try device.pipeline(command.pipeline)

            case .SetVertexBuffer, .SetIndexBuffer, .DrawIndirect,
                 .DrawIndexedIndirect, .DispatchIndirect:
                discard try device.buffer(command.buffer)

            case .DrawIndexedIndirectCount:
                discard try device.buffer(command.buffer)
                discard try device.buffer(command.destination)

            case .CopyBuffer:
                discard try device.buffer(command.buffer)
                discard try device.buffer(command.destination)

            case .CopyBufferToTexture:
                discard try device.buffer(command.buffer)
                discard try device.texture(command.texture)

            case .GenerateMipmaps:
                discard try device.texture(command.texture)

            case .WriteTimestamp, .ResetQueries:
                discard try device.queryPool(command.pool)

            case .Barrier:
                try .validateBarriers(command)

            case .BuildAccelerationStructure:
                discard try device.structure(command.structure)

            case .DrawMeshTasks, .DrawMeshTasksIndirect, .DrawMeshTasksIndirectCount:
                try .validateMeshDraw(command)

            default:
                break
            }
        }
    }

    // Checks that the resources the barriers of a `Barrier` command name belong to the device.
    mtd validateBarriers(command: Command) fail
    {
        let device = .device
        for barrier in .list.barriersOf(command)
        {
            switch barrier.resource
            {
            case .Buffer:  discard try device.buffer(barrier.buffer)
            case .Texture: discard try device.texture(barrier.texture)
            case .Target:  discard try device.target(barrier.target)
            case .AccelerationStructure: discard try device.structure(barrier.structure)
            }
        }
    }

    // Runs the list.
    mtd run() fail
    {
        for command, index in .list.commands
        {
            switch command.kind
            {
            case .BeginPass, .BeginTexturePass, .BeginDepthPass:
                if .list.isResumed() and .resumedBegin == Swag.U64.Max
                {
                    .resumedBegin = index
                }

            case .EndPass:
                if .list.isSuspended()
                {
                    .suspendedEnd = index
                }

            default:
                break
            }
        }

        for command, index in .list.commands
        {
            try .runCommand(command, index)
        }

        if .pass.active and not .list.isSuspended()
        {
            fail Errors.BadParameterError{"a command list ends inside a pass"}
        }
    }

    // Runs one command.
    mtd runCommand(command: Command, index: u64) fail
    {
        let device = .device
        switch command.kind
        {
        case .BeginPass:
            try .beginOutsidePass("a pass begins inside another pass")
            try .beginPass(command, index)

        case .BeginTexturePass:
            try .beginOutsidePass("a texture pass begins inside another pass")
            try .beginTexturePass(command, index)

        case .BeginDepthPass:
            try .beginOutsidePass("a depth pass begins inside another pass")
            try .beginDepthPass(command, index)

        case .EndPass:
            try .endPass(index)

        case .SetPipeline:
            .pipeline = try device.pipeline(command.pipeline)

        case .SetVertexBuffer:
            if command.slot >= MaxVertexSlots
            {
                fail Errors.BadParameterError{"vertex buffer slots must be below 8"}
            }

            discard try device.buffer(command.buffer)
            .slots[command.slot] = {true, command.buffer.id, command.offset, command.stride}

        case .SetIndexBuffer:
            discard try device.buffer(command.buffer)
            .indexBuffer = command.buffer.id
            .indexOffset = command.offset
            .indexFormat = command.indexFormat

        case .SetPushConstants:
            if command.dataSize > MaxPushConstantBytes
            {
                fail Errors.BadParameterError{"push constants are larger than 128 bytes"}
            }

            Memory.clear(.push.buffer, MaxPushConstantBytes)
            Memory.copy(.push.buffer, .list.data.storage() + command.dataOffset, command.dataSize)
            .pushSize = cast(u32, command.dataSize)

        case .Draw:
            device.counters.draws += 1
            try .drawVertices(command.count, 1, command.first, 0)

        case .DrawIndexed:
            device.counters.draws += 1
            try .drawIndexed(command.count, command.instances ? command.instances : 1, command.first, command.baseVertex, 0)

        case .DrawIndirect:
            try .drawIndirect(command, false, command.count)

        case .DrawIndexedIndirect:
            try .drawIndirect(command, true, command.count)

        case .DrawIndexedIndirectCount:
            let counts = try device.buffer(command.destination)
            let words  = try readWords(counts, command.countOffset, 1)
            try .drawIndirect(command, true, Math.min(words[0], command.count))

        case .Dispatch:
            try .dispatch(command.groups)

        case .DispatchIndirect:
            let buffer = try device.buffer(command.buffer)
            let words  = try readWords(buffer, command.offset, 3)
            try .dispatch([words[0], words[1], words[2]])

        case .Barrier:
            try .requireOutsidePass("a barrier is recorded inside a pass")

        case .CopyBuffer:
            try .requireOutsidePass("a copy runs inside a pass")
            try .copyBuffer(command)

        case .CopyBufferToTexture:
            try .requireOutsidePass("a copy runs inside a pass")
            try .copyBufferToTexture(command)

        case .SetRegion:
            if not .pass.active
            {
                fail Errors.BadParameterError{"a region is set outside a pass"}
            }

            .pass.region  = command.region.clippedTo({0, 0, .pass.width, .pass.height})
            .pass.scissor = .pass.region

        case .SetScissor:
            if not .pass.active
            {
                fail Errors.BadParameterError{"a scissor is set outside a pass"}
            }

            .pass.scissor = command.region.clippedTo(.pass.area)

        case .WriteTimestamp:
            try .requireOutsidePass("a timestamp is written inside a pass")
            let pool = try device.queryPool(command.pool)
            if pool.statistics
            {
                fail Errors.BadParameterError{"a timestamp write needs a timestamp query pool"}
            }

            if command.first >= pool.values.count
            {
                fail Errors.BadParameterError{"a timestamp is written past its query pool"}
            }

            device.clock += CpuTimestampStep
            pool.values[command.first] = device.clock

        case .ResetQueries:
            try .requireOutsidePass("queries are reset inside a pass")
            let pool = try device.queryPool(command.pool)
            if command.first + command.count > pool.values.count
            {
                fail Errors.BadParameterError{"the queries reset leave the query pool"}
            }

            for query in command.count
            {
                pool.values[command.first + query] = 0
            }

        case .GenerateMipmaps:
            try .requireOutsidePass("mipmaps are built inside a pass")
            let texture = try device.texture(command.texture)
            try device.generateMips(texture)

        case .BuildAccelerationStructure:
            try .requireOutsidePass("an acceleration structure is built inside a pass")
            try device.buildStructure(command.structure, command.count, command.keep)

        case .DrawMeshTasks, .DrawMeshTasksIndirect, .DrawMeshTasksIndirectCount:
            try .drawMesh(command)
        }
    }

    // Fails when a pass is active.
    mtd requireOutsidePass(message: string) fail
    {
        if .pass.active
        {
            fail Errors.BadParameterError{message}
        }
    }

    // Fails when a pass is active, which a pass that begins must not find.
    mtd beginOutsidePass(message: string) fail
    {
        try .requireOutsidePass(message)
    }

    // Returns the clear value of a color as four floats.
    func colorOf(value: Vector4)->[4] f32 => [value.x, value.y, value.z, value.w]

    // Begins a pass over a target.
    //
    // The pass clears the color and depth images, or only the depth when it keeps the colors, unless
    // it continues a pass of the list before.
    mtd beginPass(command: Command, index: u64) fail
    {
        let device       = .device
        let target       = try device.target(command.target)
        let desc         = target.desc
        let resumed      = index == .resumedBegin
        let multisampled = desc.samples > 1

        // A region pass clears and draws the region alone.
        var region = PassRegion{0, 0, desc.width, desc.height}
        var clear  = PassRegion{}
        if command.region.width
        {
            if multisampled or
               command.region.x + command.region.width > desc.width or
               command.region.y + command.region.height > desc.height
            {
                fail Errors.BadParameterError{"a region pass draws into a region of a single-sample target"}
            }

            region = command.region
            clear  = command.region
        }

        .pass = {}
        with .pass
        {
            .active     = true
            .target     = command.target.id
            .width      = desc.width
            .height     = desc.height
            .samples    = desc.samples
            .colorCount = desc.colorCount
            .region     = region
            .scissor    = region
            .area       = region
            .hasDepth   = true
            .depth      = {ref target.depth, 0, 0}
        }

        for color in desc.colorCount
        {
            let image = multisampled ? ref target.samples[color] : ref target.colors[color]
            .pass.colors[color] = {image, 0, 0}
            if not resumed and not command.keep
            {
                try device.clearImage(image, 0, 0, desc.width, desc.height, colorOf(command.clearColor), clear)
            }
        }

        if not resumed and (not command.keep or command.clearKeptDepth)
        {
            try device.clearImage(ref target.depth, 0, 0, desc.width, desc.height, [command.clearDepth, 0, 0, 1], clear)
        }

        device.counters.passes += 1
    }

    // Begins a pass over one level of a layer of each of several textures, which it clears.
    mtd beginTexturePass(command: Command, index: u64) fail
    {
        let device  = .device
        let resumed = index == .resumedBegin
        var views: Array!{TextureView}
        let listed  = .list.viewsOf(command)
        if listed.count
        {
            views.add(listed)
        }
        else
        {
            views.add(TextureView{command.texture, command.level, command.face, command.layer})
        }

        if views.count > MaxColorImages
        {
            fail Errors.BadParameterError{"a texture pass draws into more than four textures"}
        }

        .pass = {}
        var width, height: u32
        for slot in views.count
        {
            let view = views[slot]
            let (texture, viewWidth, viewHeight) = try device.textureView(view)
            if not texture.desc.renderable or
               texture.desc.format == .Depth32Float or
               texture.desc.dimension == .Texture3D
            {
                fail Errors.BadParameterError{"a texture pass draws into a texture that is not a renderable color texture of one or several 2D images"}
            }

            if slot and (viewWidth != width or viewHeight != height)
            {
                fail Errors.BadParameterError{"the textures of a texture pass differ in size"}
            }

            width  = viewWidth
            height = viewHeight
            let image = CpuDevice.imageOf(texture.desc.dimension, view)
            .pass.colors[slot] = {ref texture.texture, view.level, image}
            if not resumed and not command.keep
            {
                try device.clearImage(ref texture.texture, view.level, image, width, height, colorOf(command.clearColor), {})
            }
        }

        // The depth image of a target, read for the tests of the pass.
        if command.target.isValid()
        {
            let target = try device.target(command.target)
            if target.desc.samples != 1 or target.desc.width != width or target.desc.height != height
            {
                fail Errors.BadParameterError{"the depth image of a texture pass is single-sampled and has the size of the textures"}
            }

            .pass.hasDepth = true
            .pass.depth    = {ref target.depth, 0, 0}
        }

        with .pass
        {
            .active     = true
            .width      = width
            .height     = height
            .samples    = 1
            .colorCount = cast(u32, views.count)
            .region     = {0, 0, width, height}
            .scissor    = .region
            .area       = .region
        }

        device.counters.passes += 1
    }

    // Begins a pass that draws depth only into a region of a depth texture, which it clears unless
    // the command keeps its depths.
    mtd beginDepthPass(command: Command, index: u64) fail
    {
        let device = .device
        let view   = TextureView{command.texture, command.level, command.face, command.layer}
        let (texture, width, height) = try device.textureView(view)
        if not texture.desc.renderable or texture.desc.format != .Depth32Float
        {
            fail Errors.BadParameterError{"a depth pass draws into a renderable depth texture"}
        }

        let left   = Math.min(command.region.x, width)
        let top    = Math.min(command.region.y, height)
        let right  = command.region.width ? Math.min(left + command.region.width, width) : width
        let bottom = command.region.height ? Math.min(top + command.region.height, height) : height
        let image  = CpuDevice.imageOf(texture.desc.dimension, view)
        .pass = {}
        with .pass
        {
            .active   = true
            .width    = width
            .height   = height
            .samples  = 1
            .region   = {left, top, right - left, bottom - top}
            .scissor  = .region
            .area     = .region
            .hasDepth = true
            .depth    = {ref texture.texture, view.level, image}
        }

        if index != .resumedBegin and not command.keep
        {
            try device.clearImage(ref texture.texture, view.level, image, width, height, [command.clearDepth, 0, 0, 1], .pass.region)
        }

        device.counters.passes += 1
    }

    // Ends the pass, and resolves the samples of its target when it is the last part of the pass.
    mtd endPass(index: u64) fail
    {
        if not .pass.active
        {
            fail Errors.BadParameterError{"a pass ends outside a pass"}
        }

        let handle  = .pass.target
        let samples = .pass.samples
        .pass.active = false
        if not handle or samples <= 1 or index == .suspendedEnd
        {
            return
        }

        let target = .device.targets.find(handle)
        if target
        {
            let custom = target.desc.resolve.isValid()
            try .device.resolveTarget(target, custom)
            if custom
            {
                try .resolveCustom(target)
            }
        }
    }

    // Resolves color image zero of a target with the pipeline of its description: one full-screen
    // triangle in a pass of its own, which reads the multisampled image through the texture table
    // entry of the target ([[Gpu.ResolveConstants]]).
    mtd resolveCustom(target: *CpuTarget) fail
    {
        var pass = CpuEncoder{device: .device, list: .list}
        pass.pipeline = try .device.pipeline(target.desc.resolve)
        with pass.pass
        {
            .active     = true
            .width      = target.desc.width
            .height     = target.desc.height
            .samples    = 1
            .colorCount = 1
            .region     = {0, 0, target.desc.width, target.desc.height}
            .scissor    = .region
            .area       = .region
            .colors[0]  = {ref target.colors[0], 0, 0}
        }

        var constants = ResolveConstants{samples: target.entry}
        Memory.copy(pass.push.buffer, cast(*const u8, ref constants), #sizeof(ResolveConstants))
        pass.pushSize = cast(u32, #sizeof(ResolveConstants))
        .device.counters.draws += 1
        try pass.drawVertices(3, 1, 0, 0)
    }

    // Copies a range of a buffer into another.
    mtd copyBuffer(command: Command) fail
    {
        let source      = try .device.buffer(command.buffer)
        let destination = try .device.buffer(command.destination)
        if command.offset + command.size > source.desc.size or command.dataOffset + command.size > destination.desc.size
        {
            fail Errors.BadParameterError{"a buffer copy reaches past its buffers"}
        }

        Memory.copy(destination.data.storage() + command.dataOffset, source.data.storage() + command.offset, command.size)
        .device.counters.copies += 1
    }

    // Copies the bytes of a buffer into one image of one level of a texture.
    mtd copyBufferToTexture(command: Command) fail
    {
        let source = try .device.buffer(command.buffer)
        let view   = TextureView{command.texture, command.level, command.face, command.layer}
        let (texture, width, height) = try .device.textureView(view)
        let copy   = try textureCopyArea(texture.desc.format, width, height, command.region, command.offset, source.desc.size)
        let from   = Swag.makeSlice(cast([*] const u8, source.data.storage() + command.offset), copy.bytes)
        let image  = CpuDevice.imageOf(texture.desc.dimension, view)
        if command.region.width
        {
            let layer = texture.desc.dimension == .Texture3D ? 0 : image
            let slice = texture.desc.dimension == .Texture3D ? image : 0
            try texture.texture.uploadRegion(view.level, layer, copy.area.x, copy.area.y, slice, copy.area.width, copy.area.height, 1, from)
        }
        else
        {
            try .device.writeImage(ref texture.texture, view.level, image, from)
        }

        .device.counters.copies += 1
    }

    // Returns the bindings of the draw or dispatch that runs now.
    mtd bindings()->CpuBindings
    {
        var result = CpuBindings{device: .device}
        result.push     = .push
        result.pushSize = .pushSize
        if .pipeline
        {
            result.pushSize = Math.max(.pushSize, .pipeline.pushBytes)
        }

        return result
    }

    // Returns the fixed-function state of a draw with the bound pipeline into the pass.
    mtd rasterState(pipeline: *const CpuPipeline)->SoftGpu.RasterState
    {
        let depth = .pass.hasDepth and pipeline.depthTest
        var result: SoftGpu.RasterState
        with result
        {
            .topology = .TriangleList
            .cullMode = pipeline.cullMode == .Back ? SoftGpu.Raster.CullMode.Back : SoftGpu.Raster.CullMode.None

            // The Vulkan device draws with the opposite winding: the windings swap.
            .frontFace          = pipeline.frontFace == .CounterClockwise ? SoftGpu.Raster.FrontFace.Clockwise : SoftGpu.Raster.FrontFace.CounterClockwise
            .clipDepth          = .NegativeOneToOne
            .viewport           = {cast(f32, me.pass.region.x), cast(f32, me.pass.region.y), cast(f32, me.pass.region.width), cast(f32, me.pass.region.height), 0, 1}
            .scissorEnable      = true
            .scissor            = {cast(s32, me.pass.scissor.x), cast(s32, me.pass.scissor.y), me.pass.scissor.width, me.pass.scissor.height}
            .samples            = me.pass.samples
            .alphaToCoverage    = pipeline.alphaToCoverage and me.pass.samples > 1
            .depthTest          = depth
            .depthWrite         = depth and pipeline.depthWrite
            .depthBias          = pipeline.depthBias
            .depthBiasSlope     = pipeline.slopeBias
            .varyingCount       = pipeline.varyingCount
            .flatMask           = pipeline.flatMask
            .noPerspectiveMask  = pipeline.noPerspectiveMask
            .centroidMask       = pipeline.centroidMask
            .shaderWritesDepth  = pipeline.writesDepth
            .shaderMayDiscard   = pipeline.mayDiscard
            .earlyFragmentTests = pipeline.earlyTests
            .sampleShading      = pipeline.sampleShading and me.pass.samples > 1
        }

        switch pipeline.depthCompare
        {
        case .Less:      result.depthCompare = .Less
        case .LessEqual: result.depthCompare = .LessEqual
        case .Equal:     result.depthCompare = .Equal
        case .Greater:   result.depthCompare = .Greater
        case .Always:    result.depthCompare = .Always
        }

        // Every color image blends and writes alike. Only straight alpha weights source RGB.
        var blend: SoftGpu.Raster.BlendState
        blend.writeMask = cast(u32, pipeline.colorWriteMask)
        if pipeline.blend != .Opaque
        {
            let destination = pipeline.blend == .Additive or pipeline.blend == .Maximum ? SoftGpu.Raster.BlendFactor.One : SoftGpu.Raster.BlendFactor.OneMinusSrcAlpha
            let source      = pipeline.blend == .DestinationOut ? SoftGpu.Raster.BlendFactor.Zero : SoftGpu.Raster.BlendFactor.One
            blend.enable   = true
            blend.srcColor = pipeline.blend == .StraightAlpha ? .SrcAlpha : source
            blend.dstColor = destination
            blend.srcAlpha = source
            blend.dstAlpha = destination
            if pipeline.blend == .Maximum
            {
                blend.colorOp = .Max
                blend.alphaOp = .Max
            }
            else if pipeline.blend == .ConsumeAlpha
            {
                blend.srcColor = .DstAlpha
                blend.dstColor = .OneMinusDstAlpha
                blend.srcAlpha = .Zero
                blend.dstAlpha = .Zero
            }
        }

        for color in MaxColorImages
        {
            result.blend[color] = blend
        }

        return result
    }

    // Returns the attachments of the pass, as the rasterizer draws into them.
    mtd attachments()->SoftGpu.Attachments
    {
        var result: SoftGpu.Attachments
        for color in .pass.colorCount
        {
            result.colors[color] = cast(SoftGpu.IAttachment, ref .pass.colors[color])
        }

        result.colorCount = .pass.colorCount
        if .pass.hasDepth
        {
            result.depth = cast(SoftGpu.IAttachment, ref .pass.depth)
        }

        return result
    }

    // Draws `vertexCount` vertices as triangles, `instanceCount` times.
    mtd drawVertices(vertexCount, instanceCount, firstVertex, firstInstance: u32) fail
        where ends any CpuPipeline.fragmentCopies
    {
        var raw: Array!{u32}
        for vertex in vertexCount
        {
            raw.add(firstVertex + vertex)
        }

        try .drawPrimitives(raw.toSlice(), 0, instanceCount, firstInstance)
    }

    // Draws `indexCount` indices of the bound index buffer as triangles, `instanceCount` times.
    mtd drawIndexed(indexCount, instanceCount, firstIndex: u32, baseVertex: s32, firstInstance: u32) fail
        where ends any CpuPipeline.fragmentCopies
    {
        let buffer = try .device.buffer({.indexBuffer})
        let size   = .indexFormat == .U16 ? 2_u64 : 4_u64
        let first  = .indexOffset + cast(u64, firstIndex) * size
        if first + cast(u64, indexCount) * size > buffer.desc.size
        {
            fail Errors.BadParameterError{"an indexed draw reads past its index buffer"}
        }

        var raw: Array!{u32}
        let bytes = buffer.data.storage() + first
        for index in indexCount
        {
            if size == 2
            {
                raw.add(deref cast(*const u16, bytes + cast(u64, index) * 2))
            }
            else
            {
                raw.add(deref cast(*const u32, bytes + cast(u64, index) * 4))
            }
        }

        try .drawPrimitives(raw.toSlice(), baseVertex, instanceCount, firstInstance)
    }

    // Draws the records of an indirect draw, `count` of them.
    mtd drawIndirect(command: Command, indexed: bool, count: u32) fail
        where ends any CpuPipeline.fragmentCopies
    {
        let buffer = try .device.buffer(command.buffer)
        let words  = indexed ? 5_u32 : 4_u32
        for record in count
        {
            let at = try readWords(buffer, command.offset + cast(u64, record) * command.stride, words)
            .device.counters.draws += 1
            if indexed
            {
                try .drawIndexed(at[0], at[1], at[2], cast(s32, at[3]), at[4])
            }
            else
            {
                try .drawVertices(at[0], at[1], at[2], at[3])
            }
        }
    }

    // Runs the vertex stage for the vertices of a draw, then hands its primitives to the rasterizer.
    //
    // `raw` holds the index of each vertex, three to a triangle. A vertex of the draw runs once
    // for each instance, however many times its index appears.
    mtd drawPrimitives(raw: [..] const u32, baseVertex: s32, instanceCount, firstInstance: u32) fail
        where ends any CpuPipeline.fragmentCopies
    {
        if not .pass.active
        {
            fail Errors.BadParameterError{"a draw runs outside a pass"}
        }

        if not .pipeline or .pipeline.compute
        {
            fail Errors.BadParameterError{"a draw has no graphics pipeline"}
        }

        if .pipeline.meshed
        {
            fail Errors.BadParameterError{"a mesh pipeline draws through drawMeshTasks"}
        }

        if not raw.count or not instanceCount
        {
            return
        }

        var state       = .rasterState(.pipeline)
        var bindings    = .bindings()
        let bindingsItf = cast(SoftGpu.Spirv.IBindings, ref bindings)
        var attachments = .attachments()
        var runner      = CpuFragmentRunner{module: ref .pipeline.fragment, entry: ref .pipeline.fragment.entryPoints[.pipeline.fragmentEntry],
                                            bindings: bindingsItf, count: .pipeline.varyingCount}
        let runnerItf = cast(SoftGpu.IFragmentRunner, ref runner)

        // The vertices that share an index share their shading, when the indices stay in a range
        // that a table can cover.
        var smallest = Swag.U32.Max
        var largest  = 0_u32
        for index in raw
        {
            smallest = Math.min(smallest, index)
            largest  = Math.max(largest, index)
        }

        let range = cast(u64, largest) - smallest + 1
        var first: Array!{u32}
        if range <= raw.count * 4 + 1024
        {
            first.resize(range)
        }

        var vertices: Array!{SoftGpu.VertexOutput}
        var shaded:   Array!{u32}
        var indices:  Array!{u32}
        for instance in instanceCount
        {
            shaded.clear()
            indices.clear()
            first.fill(Swag.U32.Max)
            for index in raw
            {
                var slot = Swag.U32.Max
                if first.count
                {
                    slot = first[index - smallest]
                }

                if slot == Swag.U32.Max
                {
                    slot = cast(u32, shaded.count)
                    shaded.add(index)
                    if first.count
                    {
                        first[index - smallest] = slot
                    }
                }

                indices.add(slot)
            }

            try .runVertices(shaded.toSlice(), baseVertex, firstInstance + instance, bindingsItf, ref vertices)

            let vertexOutput = vertices.toSlice()
            let indexList    = indices.toSlice()
            let bands        = .bandCount(ref state, vertexOutput, indexList)
            if bands > 1
            {
                try .drawBands(ref state, vertexOutput, indexList, ref attachments, bindingsItf, bands)
            }
            else
            {
                try SoftGpu.Raster.drawIndexed(ref state, vertexOutput, indexList, ref attachments, runnerItf)
            }
        }
    }

    // Returns the number of bands of rows a draw is shaded in at the same time, one when it runs alone.
    //
    // A draw splits when the device allows it, the pool has workers, the fragment stage writes only
    // its outputs, and the primitives cover enough pixels, by the area of their boxes on the screen,
    // to be worth the split.
    mtd bandCount(state: *const SoftGpu.RasterState, vertices: [..] const SoftGpu.VertexOutput, indices: [..] const u32)->u32
    {
        let pipeline = unwrap .pipeline
        if not .device.threads or
           not pipeline.fragmentPure or
           state.topology != .TriangleList or
           Swag.workerCount() < 2
        {
            return 1
        }

        let rows = cast(s32, state.scissor.height)
        if rows < cast(s32, CpuMinBandRows * 2)
        {
            return 1
        }

        // The pixels the boxes of the triangles cover, of the viewport.
        var area = 0_f32
        let full = state.viewport.width * state.viewport.height
        var at   = 0_u64
        while at + 2 < indices.count
        {
            let a = vertices[indices[at]].position
            let b = vertices[indices[at + 1]].position
            let c = vertices[indices[at + 2]].position
            if a.w <= 0 or b.w <= 0 or c.w <= 0
            {
                area += full
            }
            else
            {
                let x0 = Math.min(a.x / a.w, b.x / b.w, c.x / c.w)
                let x1 = Math.max(a.x / a.w, b.x / b.w, c.x / c.w)
                let y0 = Math.min(a.y / a.w, b.y / b.w, c.y / c.w)
                let y1 = Math.max(a.y / a.w, b.y / b.w, c.y / c.w)
                let w  = Math.max(Math.min(x1, 1) - Math.max(x0, -1), 0)
                let h  = Math.max(Math.min(y1, 1) - Math.max(y0, -1), 0)
                area += w * h * 0.25 * full
            }

            if area >= CpuMinParallelPixels
            {
                break
            }

            at += 3
        }

        if area < CpuMinParallelPixels
        {
            return 1
        }

        return Math.min(cpuParts() * CpuBlocksPerPart, cast(u32, rows) / CpuMinBandRows)
    }

    // Shades a draw in `bands` bands of rows at the same time, each with a module of its own.
    mtd drawBands(state: *const SoftGpu.RasterState, vertices: [..] const SoftGpu.VertexOutput, indices: [..] const u32, attachments: *const SoftGpu.Attachments, bindings: SoftGpu.Spirv.IBindings, bands: u32) fail
        where ends any CpuPipeline.fragmentCopies
    {
        let pipeline = unwrap .pipeline
        let parts    = Math.min(cpuParts(), bands)
        try fillModules(ref pipeline.fragmentCopies, pipeline.fragmentWords.toSlice(), parts - 1, .device.checkShaders)

        // Every band after the first starts on an even row of the window, as the quads do.
        let rows = cast(s32, state.scissor.height)
        var each = (rows + cast(s32, bands) - 1) / cast(s32, bands)
        each = (each + 1) & ~1
        var job = CpuBandDraw{state: deref state, vertices: vertices, indices: indices, attachments: attachments,
                              bindings: bindings, pipeline: pipeline,
                              firstRow: state.scissor.y, endRow: state.scissor.y + rows, bandRows: each, bands: bands, parts: parts}
        if not pipeline.fragment.entryPoints[pipeline.fragmentEntry].readsPrimitiveId and
           state.viewport.width > 0 and
           state.viewport.height > 0 and
           (indices.count % 3) == 0
        {
            job.binned = true
            job.bin()
        }

        try parallel for |ref job| part in parts
        {
            try CpuBandDraw.runPart(ref job, cast(u32, part))
        }
    }

    // Runs the vertex stage for the vertices `shaded` names, into `vertices` in the same order.
    //
    // A vertex shader that writes only its outputs gives each vertex the same result whichever
    // vertex runs before it, so the vertices are shared between threads, each with a module of its
    // own, when there are enough of them.
    mtd runVertices(shaded: [..] const u32, baseVertex: s32, instance: u32, bindings: SoftGpu.Spirv.IBindings, vertices: *Array!{SoftGpu.VertexOutput}) fail
    {
        let pipeline = unwrap .pipeline
        vertices.resize(shaded.count)
        if not .device.threads or
           not pipeline.vertexPure or
           shaded.count < CpuMinParallelVertices or
           Swag.workerCount() < 2
        {
            for vertex, slot in shaded
            {
                vertices.storage()[slot] = try .runVertex(vertex, baseVertex, instance, bindings, ref pipeline.vertex)
            }

            return
        }

        let parts = Math.min(cpuParts(), cast(u32, shaded.count / CpuMinParallelVertices) + 1)
        try fillModules(ref pipeline.vertexCopies, pipeline.vertexWords.toSlice(), parts - 1, .device.checkShaders)
        var job = CpuVertexJob{encoder: me, shaded: shaded, baseVertex: baseVertex, instance: instance, bindings: bindings,
                               output: vertices.storage(), pipeline: pipeline, parts: parts}
        try parallel for |ref job| part in parts
        {
            try CpuVertexJob.runPart(ref job, cast(u32, part))
        }
    }

    // Fetches the attributes of one vertex from the bound vertex buffers and runs the vertex stage.
    mtd runVertex(index: u32, baseVertex: s32, instance: u32, bindings: SoftGpu.Spirv.IBindings, module: *SoftGpu.Spirv.Module)->SoftGpu.VertexOutput fail
        where ends module.machine.faults
    {
        if not .pipeline
        {
            fail Errors.BadParameterError{"a draw has no graphics pipeline"}
        }

        let vertex = cast(s64, index) + baseVertex
        if vertex < 0
        {
            fail Errors.BadParameterError{"a draw reads a vertex before the first of its buffers"}
        }

        var inputs: SoftGpu.Spirv.VertexInputs
        inputs.vertexIndex   = cast(u32, vertex)
        inputs.instanceIndex = instance
        inputs.baseVertex    = cast(u32, baseVertex)
        for attribute in .pipeline.attributes
        {
            let slot = .slots[attribute.slot]
            if not slot.bound
            {
                fail Errors.BadParameterError{"a vertex attribute reads a vertex buffer slot nothing is bound to"}
            }

            let buffer = try .device.buffer({slot.buffer})
            let size   = attribute.format.byteCount()
            let at     = slot.offset + cast(u64, vertex) * slot.stride + attribute.offset
            if at > buffer.desc.size or size > buffer.desc.size - at
            {
                fail Errors.BadParameterError{"a vertex attribute reads past its vertex buffer"}
            }

            let source = buffer.data.storage() + at
            var values: [4] f32 = [0, 0, 0, 1]
            if attribute.format == .Unorm8x4
            {
                for component in 4
                {
                    values[component] = cast(f32, source[component]) / 255
                }
            }
            else
            {
                Memory.copy(values.buffer, source, size)
            }

            for component in 4
            {
                inputs.attributes[attribute.location * 4 + component] = cast #bit (u32, values[component])
            }
        }

        var outputs: SoftGpu.Spirv.VertexOutputs
        module.runVertex(ref module.entryPoints[.pipeline.vertexEntry], bindings, ref inputs, ref outputs)

        var result: SoftGpu.VertexOutput
        result.position      = {outputs.position[0], outputs.position[1], outputs.position[2], outputs.position[3]}
        result.pointSize     = outputs.pointSize
        result.layer         = outputs.layer
        result.viewportIndex = outputs.viewportIndex
        for location in SoftGpu.Raster.MaxVaryings
        {
            result.varyings[location] = varyingOf(outputs.varyings, location)
        }

        return result
    }

    // Runs the compute stage of the bound pipeline on a grid of work groups.
    mtd dispatch(groups: [3] u32) fail
    {
        try checkDispatchGroupCounts(groups, .device.caps.maxDispatchGroups)
        try .requireOutsidePass("a dispatch runs inside a pass")
        if not .pipeline or not .pipeline.compute
        {
            fail Errors.BadParameterError{"a dispatch has no compute pipeline"}
        }

        .device.counters.dispatches += 1
        if not groups[0] or not groups[1] or not groups[2]
        {
            return
        }

        var bindings = .bindings()
        let itf      = cast(SoftGpu.Spirv.IBindings, ref bindings)
        let pipeline = .pipeline
        let entry    = ref pipeline.compiled.entryPoints[pipeline.compiledEntry]
        let total    = cast(u64, groups[0]) * groups[1] * groups[2]
        var blocks   = 1_u32
        if .device.threads and
           pipeline.compiledSplits and
           total > 1 and
           Swag.workerCount() >= 2 and
           total * entry.localSize[0] * entry.localSize[1] * entry.localSize[2] >= CpuMinParallelInvocations
        {
            blocks = cast(u32, Math.min(cast(u64, cpuParts() * CpuBlocksPerPart), total))
        }

        if blocks < 2
        {
            pipeline.compiled.runCompute(entry, itf, groups)
            return
        }

        let parts = Math.min(cpuParts(), blocks)
        try fillModules(ref pipeline.compiledCopies, pipeline.compiledWords.toSlice(), parts - 1, .device.checkShaders)
        var job = CpuSplitDispatch{pipeline: pipeline, bindings: itf, groups: groups, total: total, blocks: blocks, parts: parts}
        parallel for |ref job| part in parts
        {
            CpuSplitDispatch.runPart(ref job, cast(u32, part))
        }
    }
}

// Reads `count` little-endian 32-bit words from byte `offset` of `buffer`.
func readWords(buffer: *const CpuBuffer, offset: u64, count: u32)->[5] u32 fail
{
    if offset > buffer.desc.size or cast(u64, count) * 4 > buffer.desc.size - offset
    {
        fail Errors.BadParameterError{"indirect arguments reach past their buffer"}
    }

    var result: [5] u32
    Memory.copy(result.buffer, buffer.data.storage() + offset, cast(u64, count) * 4)
    return result
}
