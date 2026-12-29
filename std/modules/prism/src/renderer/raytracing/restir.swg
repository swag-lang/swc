#global internal

using Core, Core.Math

struct EmissiveBuffer
{
    buffer: BufferHandle
    entry:  Descriptor
}

impl EmissiveBuffer
{
    func create(device: IDevice, bytes: u64)->EmissiveBuffer fail
    {
        let buffer = try device.createBuffer({size: bytes, usage: .Storage | .CopySource}, [])
        defer #fail device.destroyBuffer(buffer)
        return {buffer, try device.createBufferDescriptor(buffer, 0, 0)}
    }

    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.entry)
        device.destroyBuffer(.buffer)
        deref me = {}
    }
}

struct EmissiveHistory
{
    size:       [2] u32
    capacity:   u64
    surfaces:   EmissiveBuffer
    reservoirs: EmissiveBuffer
    filtered:   EmissiveBuffer
}

impl EmissiveHistory
{
    mtd release(device: IDevice)
    {
        .surfaces.release(device)
        .reservoirs.release(device)
        .filtered.release(device)
        .size     = [0, 0]
        .capacity = 0
    }
}

// The direct light of the emissive triangles of the scene in the raster frame, by reservoir
// resampling in compute over the [[RayScene]] of the renderer (`shaders/restir.swg`).
//
// Each frame, a first dispatch takes the surface of every pixel from the G-buffer, or by a camera
// ray where the G-buffer does not tell it all, draws light candidates by power and reuses the
// reservoir the previous frame kept at the reprojected pixel; a second dispatch reuses the reservoirs of neighbors and shades the chosen sample
// through a shadow ray; a third averages the light over the past frames and the pixels around.
// The forward pass adds the result to the surface it shades when the distances agree.
//
// The surfaces, the reservoirs and the filtered light alternate between two buffers, so that a pixel
// compares its surface with the one the previous frame saw there, and reuses what it kept. The
// previous bank keeps its original size for reprojection when the new render size changes.
struct EmissiveLighting
{
    pipelines:              [PassCount] PipelineHandle
    history:                [2] EmissiveHistory
    light:                  EmissiveBuffer     // Packed light before the filter. Receiver geometry stays in the surface table.
    radiance:               EmissiveBuffer     // Light and distance read by the forward pass.
    materials:              EmissiveBuffer     // Only current shading needs material properties.
    scratchCapacity:        u64
    lightRevision:          u64     // Identity and area of the triangles in the reservoirs.
    frame:                  u32     // Frames since the history restarted.
    current:                u32     // Surface and reservoir buffers of this frame.
    previousViewProjection: Matrix4x4
    previousJitter:         Vector2     // Sub-pixel offset of the previous frame, in clip units.

    // Recorders of the current frame: the choice of the samples, their shading and the filter.
    passes: [PassCount] EmissiveLightingPass
}

impl EmissiveLighting
{
    const BufferCount = 9_u64
    const PassCount   = 3_u64

    // Bytes a pixel takes in each buffer.
    const SurfaceBytes   = 16_u64
    const ReservoirBytes = 16_u64
    const LightBytes     = 4_u64
    const PastBytes      = 8_u64
    const RadianceBytes  = #sizeof(Vector4)
    const HistoryBytes   = SurfaceBytes + ReservoirBytes + PastBytes
    const ScratchBytes   = LightBytes + SurfaceBytes + RadianceBytes

    // Reports whether `create` made the pass.
    mtd const isCreated()->bool => .pipelines[0].isValid() and .pipelines[1].isValid() and .pipelines[2].isValid()

    // The rays of the camera look for the opaque surfaces behind the layers of the image.
    //
    // Each pass has its pipeline: the filter needs a quarter of the registers of the others, and then runs with more threads.
    private const DrawSwag:   [2] string = [#run passShader("drawEmissive", .Behind), #run passShader("drawEmissive", .Top | .Behind)]
    private const ShadeSwag:  [2] string = [#run passShader("shadeEmissive", .None), #run passShader("shadeEmissive", .Top)]
    private const FilterSwag: string     = #run kept(swagStage("filterEmissive", shaderFiles()))

    private func shaderFiles()->[6] string
    {
        return [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, swagFile("restir.swg", #include("shaders/restir.swg"))]
    }

    private func passShader(entry: string, mode: Shading.TraceMode)->string => kept(swagStage(entry, shaderFiles(), [cast(u64, mode)]))

    // Returns the pipeline of a pass.
    func pipelineDesc(device: IDevice, pass: u32)->ComputePipelineDesc
    {
        let variant = device.features().rayQuery ? 1_u32 : 0_u32
        let swag    = pass == 0 ? DrawSwag[variant] : pass == 1 ? ShadeSwag[variant] : FilterSwag
        let names: [PassCount] string = ["restir.draw", "restir.shade", "restir.filter"]
        return {shaders: {compute: swag, name: names[pass]}, pushConstantBytes: cast(u32, #sizeof(Shading.EmissivePush))}
    }

    // Compiles the passes on `device`.
    func create(device: IDevice)->EmissiveLighting fail
    {
        var result: #returntype
        defer #fail result.release(device)
        for ref pipeline, pass in result.pipelines
        {
            deref pipeline = try device.createComputePipeline(pipelineDesc(device, cast(u32, pass)))
        }

        return result
    }

    mtd release(device: IDevice)
    {
        for ref pipeline in .pipelines
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        for ref bank in .history
        {
            bank.release(device)
        }

        .light.release(device)
        .radiance.release(device)
        .materials.release(device)
        .scratchCapacity = 0
        .restart()
    }

    private func gridSize(width, height: u32, budget: u64)->[2] u32
    {
        let pixels = cast(u64, width) * height
        if pixels <= budget
        {
            return [width, height]
        }

        let scale   = Math.sqrt(cast(f64, budget) / cast(f64, pixels))
        let columns = Math.clamp(cast(u64, width * scale), 1, budget)
        let rows    = Math.clamp(cast(u64, height * scale), 1, budget / columns)
        return [cast(u32, columns), cast(u32, rows)]
    }

    // Keep room for both banks to reach this grid, including while their replacements coexist
    // with the old buffers. Existing capacity costs no additional memory.
    private mtd const growthBytes(pixels: u64)->u64
    {
        var bytes = pixels > .scratchCapacity ? ScratchBytes * pixels : 0
        for bank in .history where pixels > bank.capacity
        {
            bytes += HistoryBytes * pixels
        }

        return bytes
    }

    private mtd const pixelBudget(device: IDevice, pixels: u64)->u64
    {
        if not .growthBytes(pixels)
        {
            return pixels
        }

        let memory = device.memoryStatus()
        let budget = memory.localBudget()
        var free = Swag.U64.Max
        if budget or memory.localSize()
        {
            free = budget - Math.min(budget, memory.localUsage())
        }

        if device is VulkanDevice as vulkan
        {
            free = Math.min(free, vulkan.availableMemory())
        }

        if .growthBytes(pixels) <= free
        {
            return pixels
        }

        var low = 0_u64
        var high = pixels
        while high - low > 1
        {
            let middle = (low + high) / 2
            if .growthBytes(middle) <= free
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Reserves the largest grid the descriptor range and memory budget allow. A driver refusal
    // can still occur due to alignment or concurrent allocations, so retry a smaller grid.
    // False leaves the view free to render without this optional light.
    mtd prepare(device: IDevice, width, height: u32)->bool fail
    {
        // The raster pass reads each grid dimension from a packed 16-bit field.
        let columns = Math.min(width, cast(u32, Swag.U16.Max))
        let rows    = Math.min(height, cast(u32, Swag.U16.Max))
        let limit   = device.features().maxStorageBufferBytes
        var pixels  = cast(u64, columns) * rows
        if limit
        {
            pixels = Math.min(pixels, limit / SurfaceBytes)
        }

        pixels = .pixelBudget(device, pixels)
        while pixels
        {
            let size = gridSize(columns, rows, pixels)
            catch .prepareGrid(device, size) as error
            {
                var refused = error is GpuMemoryBudgetError
                if error is Gpu.Vulkan.ResultError as native
                {
                    refused = native.result == .VK_ERROR_OUT_OF_DEVICE_MEMORY or native.result == .VK_ERROR_OUT_OF_HOST_MEMORY
                }

                if not refused
                {
                    fail error
                }

                pixels = (cast(u64, size[0]) * size[1]) / 2
                continue
            }

            return true
        }

        return false
    }

    // Publish the next bank and scratch together, leaving both old banks intact on failure.
    private mtd prepareGrid(device: IDevice, size: [2] u32) fail
    {
        let pixels = cast(u64, size[0]) * size[1]
        let next = ref .history[1 - .current]
        var bank: EmissiveHistory
        var light, materials, radiance: EmissiveBuffer
        defer #fail
        {
            bank.release(device)
            light.release(device)
            materials.release(device)
            radiance.release(device)
        }

        if pixels > next.capacity
        {
            bank.capacity   = pixels
            bank.surfaces   = try EmissiveBuffer.create(device, pixels * SurfaceBytes)
            bank.reservoirs = try EmissiveBuffer.create(device, pixels * ReservoirBytes)
            bank.filtered   = try EmissiveBuffer.create(device, pixels * PastBytes)
        }

        if pixels > .scratchCapacity
        {
            light     = try EmissiveBuffer.create(device, pixels * LightBytes)
            materials = try EmissiveBuffer.create(device, pixels * SurfaceBytes)
            radiance  = try EmissiveBuffer.create(device, pixels * RadianceBytes)
        }

        if bank.capacity
        {
            next.release(device)
            deref next = bank
        }

        if light.buffer.isValid()
        {
            .light.release(device)
            .materials.release(device)
            .radiance.release(device)
            .light           = light
            .materials       = materials
            .radiance        = radiance
            .scratchCapacity = pixels
        }

        next.size = size
    }

    // Moves to the next surface, reservoir and light buffers, and prepares the recorders of this
    // frame's dispatches over `scene`.
    mtd advance(scene: *const RayScene, viewProjection: Matrix4x4, jitter: Vector2)
    {
        if .lightRevision != scene.lightRevision
        {
            .frame         = 0
            .lightRevision = scene.lightRevision
        }

        .current = 1 - .current
        let current = ref .history[.current]
        let last    = ref .history[1 - .current]
        let width   = current.size[0]
        let height  = current.size[1]
        let light   = .light.entry.index
        for ref pass, i in .passes
        {
            pass.pipeline               = .pipelines[i]
            pass.constants.scene        = scene.tables()
            pass.constants.params       = [width, height, .frame, current.reservoirs.entry.index]
            pass.constants.extra        = [last.filtered.entry.index, current.filtered.entry.index, light, 0]
            pass.constants.previousSize = [last.size[0], last.size[1]]
            pass.constants.materials    = .materials.entry.index
            pass.groupsX                = (width + 7) / 8
            pass.groupsY                = (height + 7) / 8
        }

        .passes[0].constants.tables = [current.surfaces.entry.index, last.surfaces.entry.index, last.reservoirs.entry.index, 0]
        .passes[1].constants.tables = [current.surfaces.entry.index, light, current.reservoirs.entry.index, 0]
        .passes[1].groupsX          = (width + 15) / 16     // One pixel in two of each row.
        .passes[2].constants.tables = [current.surfaces.entry.index, last.surfaces.entry.index, .radianceEntry(), 0]
        .previousViewProjection     = viewProjection
        .previousJitter             = jitter
        .frame += 1
    }

    // Returns the previous frame's view projection, or `viewProjection` when the history is new.
    mtd const previous(viewProjection: Matrix4x4)->Matrix4x4 => .frame ? .previousViewProjection : viewProjection

    // Returns how far the sub-pixel offset `jitter`, in clip units, moved since the previous frame, in
    // pixels of the previous image.
    mtd const jitterStep(jitter: Vector2)->Shading.F32x2
    {
        if not .frame
        {
            return [0, 0]
        }

        let size = .history[.current].size
        let step = (.previousJitter - jitter) * 0.5
        return [step.x * cast(f32, size[0]), step.y * cast(f32, size[1])]
    }

    // Returns the buffers of the frame that `advance` started, each before the one it alternates with.
    mtd const buffers()->[BufferCount] BufferHandle
    {
        let current = ref .history[.current]
        let last    = ref .history[1 - .current]
        return [current.surfaces.buffer, last.surfaces.buffer, current.reservoirs.buffer, last.reservoirs.buffer,
                .light.buffer, current.filtered.buffer, last.filtered.buffer, .radiance.buffer, .materials.buffer]
    }

    // Returns the light the forward pass reads, in the buffer table.
    mtd const radianceEntry()->u32 => .radiance.entry.index

    mtd const radianceExtent()->u32
    {
        let size = .history[.current].size
        return size[0] | (size[1] << 16)
    }

    // Forgets the history: the next frame starts without reuse from the previous one.
    mtd restart()
    {
        .frame = 0
    }
}

// Records one dispatch of the emissive lighting.
struct EmissiveLightingPass
{
    pipeline:  PipelineHandle
    constants: Shading.EmissivePush
    gbuffer:   GraphResource     // G-buffer the first dispatch reads its surfaces from, if any.
    groupsX:   u32
    groupsY:   u32
}

impl IRenderPass for EmissiveLightingPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants = .constants
        if .gbuffer.isValid()
        {
            // Depth, shape and reflectance, then their size, which also tells that they are there.
            let desc = ref graph.resources[.gbuffer.id - 1].desc
            constants.extra = [graph.depthDescriptor(.gbuffer).index, graph.colorDescriptor(.gbuffer, 0).index, graph.colorDescriptor(.gbuffer, 2).index, desc.width | (desc.height << 16)]
        }

        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch(.groupsX, .groupsY)
    }
}
