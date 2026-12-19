#global internal

using Core, Core.Math

// The direct light of the emissive triangles of the scene in the raster frame, by reservoir
// resampling in compute over the [[RayScene]] of the renderer (`shaders/restir.comp`).
//
// Each frame, a first dispatch takes the surface of every pixel from the G-buffer, or by a camera
// ray where the G-buffer does not tell it all, draws light candidates by power and reuses the
// reservoir the previous frame kept at the reprojected pixel; a second dispatch reuses the reservoirs of neighbors and shades the chosen sample
// through a shadow ray; a third averages the light over the past frames and the pixels around.
// The forward pass adds the result to the surface it shades when the distances agree.
//
// The surfaces, the reservoirs and the filtered light alternate between two buffers, so that a pixel
// compares its surface with the one the previous frame saw there, and reuses what it kept. The
// buffers follow the size of the frame, and the history restarts when it changes.
struct EmissiveLighting
{
    pipeline:               PipelineHandle
    surfaces:               [2] BufferHandle             // Surface of each pixel: this frame's and the previous one's.
    reservoirs:             [2] BufferHandle             // Reservoirs after the temporal reuse: this frame's and the previous one's.
    light:                  BufferHandle                 // Light of each pixel in this frame, before the filter, with its normal and distance.
    past:                   [2] BufferHandle             // Filtered light and its count of frames: this frame's and the previous one's.
    radiance:               BufferHandle                 // Light and distance of each pixel, which the forward pass reads.
    entries:                [BufferCount] Descriptor     // Entries of the buffers above, in their order.
    width:                  u32
    height:                 u32
    frame:                  u32     // Frames since the history restarted.
    current:                u32     // Surface and reservoir buffers of this frame.
    previousViewProjection: Matrix4x4
    previousJitter:         Vector2     // Sub-pixel offset of the previous frame, in clip units.

    // Recorders of the current frame: the choice of the samples, their shading and the filter.
    passes: [3] EmissiveLightingPass
}

impl EmissiveLighting
{
    const Shader = #include("shaders/restir.comp")

    const BufferCount = 8_u64

    // Bytes a pixel takes in each buffer.
    const SurfaceBytes   = 32_u64
    const ReservoirBytes = 16_u64
    const LightBytes     = 16_u64
    const PastBytes      = 8_u64

    // Reports whether `create` made the pass.
    mtd const isCreated()->bool => .pipeline.isValid()

    // Returns the compute stage of the pass.
    func source()->String
    {
        var result = String.from("#version 450\n#define TRACE_PASS_EXTRA\n")
        result += cast(string, RayScene.ShaderSource)
        result += cast(string, Shader)
        return result
    }

    // Compiles the pass on `device`.
    func create(device: IDevice)->EmissiveLighting fail
    {
        var result: #returntype
        let source = EmissiveLighting.source()
        result.pipeline = try device.createComputePipeline({shaders: {glslCompute: source, name: "restir.comp"},
                                                            pushConstantBytes: cast(u32, #sizeof(EmissiveLightingConstants))})
        return result
    }

    mtd release(device: IDevice)
    {
        device.destroyPipeline(.pipeline)
        .pipeline = {}
        .releaseBuffers(device)
    }

    // Makes the buffers match a frame of `width` by `height`.
    mtd prepare(device: IDevice, width, height: u32) fail
    {
        if width == .width and height == .height
        {
            return
        }

        .releaseBuffers(device)
        let pixels = cast(u64, width) * height
        let sizes: [BufferCount] u64 = [SurfaceBytes, SurfaceBytes, ReservoirBytes, ReservoirBytes, LightBytes, PastBytes, PastBytes, #sizeof(Vector4)]
        for i in BufferCount
        {
            let buffer = try device.createBuffer(BufferDesc{size: pixels * sizes[i], usage: .Storage | .CopySource}, [])
            switch i
            {
            case 0, 1: .surfaces[i] = buffer
            case 2, 3: .reservoirs[i - 2] = buffer
            case 4:    .light = buffer
            case 5, 6: .past[i - 5] = buffer
            default:   .radiance = buffer
            }

            .entries[i] = try device.createBufferDescriptor(buffer, 0, 0)
        }

        .width  = width
        .height = height
        .frame  = 0
    }

    // Moves to the next surface, reservoir and light buffers, and prepares the recorders of this
    // frame's dispatches over `scene`.
    mtd advance(scene: *const RayScene, viewProjection: Matrix4x4, jitter: Vector2)
    {
        .current = 1 - .current
        let last                = 1 - .current
        let surfaces:   [2] u32 = [.entries[.current].index, .entries[last].index]
        let reservoirs: [2] u32 = [.entries[2 + .current].index, .entries[2 + last].index]
        let light               = .entries[4].index
        let past:       [2] u32 = [.entries[5 + .current].index, .entries[5 + last].index]
        for ref pass in .passes
        {
            pass.pipeline        = .pipeline
            pass.constants.trace = scene.constants()
            pass.constants.trace.passParams = [.width, .height, .frame, reservoirs[0]]
            pass.constants.extra = [past[1], past[0], light, 0]
            pass.groupsX         = (.width + 7) / 8
            pass.groupsY         = (.height + 7) / 8
        }

        .passes[0].constants.trace.passTables = [surfaces[0], surfaces[1], reservoirs[1], 0]
        .passes[1].constants.trace.passTables = [surfaces[0], light, reservoirs[0], 1]
        .passes[1].groupsX                    = (.width + 15) / 16     // One pixel in two of each row.
        .passes[2].constants.trace.passTables = [surfaces[0], surfaces[1], .radianceEntry(), 2]
        .previousViewProjection               = viewProjection
        .previousJitter                       = jitter
        .frame += 1
    }

    // Returns the previous frame's view projection, or `viewProjection` when the history is new.
    mtd const previous(viewProjection: Matrix4x4)->Matrix4x4 => .frame ? .previousViewProjection : viewProjection

    // Returns how far the sub-pixel offset `jitter`, in clip units, moved since the previous frame, in
    // pixels: what separates the reprojection of a still point from the center of its pixel.
    mtd const jitterStep(jitter: Vector2)->Vector2
    {
        if not .frame
        {
            return {}
        }

        let step = .previousJitter - jitter
        return {step.x * 0.5 * cast(f32, .width), step.y * 0.5 * cast(f32, .height)}
    }

    // Returns the buffers of the frame that `advance` started, each before the one it alternates with.
    mtd const buffers()->[BufferCount] BufferHandle
    {
        let last = 1 - .current
        return [.surfaces[.current], .surfaces[last], .reservoirs[.current], .reservoirs[last], .light, .past[.current], .past[last], .radiance]
    }

    // Returns the light the forward pass reads, in the buffer table.
    mtd const radianceEntry()->u32 => .entries[BufferCount - 1].index

    // Forgets the history: the next frame starts without reuse from the previous one.
    mtd restart()
    {
        .frame = 0
    }

    private mtd releaseBuffers(device: IDevice)
    {
        for entry in .entries
        {
            device.destroyDescriptor(entry)
        }

        for buffer in .surfaces
        {
            device.destroyBuffer(buffer)
        }

        for buffer in .reservoirs
        {
            device.destroyBuffer(buffer)
        }

        for buffer in .past
        {
            device.destroyBuffer(buffer)
        }

        device.destroyBuffer(.light)
        device.destroyBuffer(.radiance)
        .entries    = [{}, {}, {}, {}, {}, {}, {}, {}]
        .surfaces   = [{}, {}]
        .reservoirs = [{}, {}]
        .light      = {}
        .past       = [{}, {}]
        .radiance   = {}
        .width      = 0
        .height     = 0
        .frame      = 0
    }
}

// Push constants of `shaders/restir.comp`.
struct EmissiveLightingConstants
{
    trace: TraceConstants
    extra: [4] u32     // Filtered light of the previous frame and of this one, then the light to filter. First dispatch: the G-buffer.
}

// Records one dispatch of the emissive lighting.
struct EmissiveLightingPass
{
    pipeline:  PipelineHandle
    constants: EmissiveLightingConstants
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
            // Depth, shape and reflectance, then the mark that they are there.
            constants.extra = [graph.depthDescriptor(.gbuffer).index, graph.colorDescriptor(.gbuffer, 0).index, graph.colorDescriptor(.gbuffer, 2).index, 1]
        }

        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch(.groupsX, .groupsY)
    }
}
