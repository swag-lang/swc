#global internal

using Core, Core.Math

// The direct light of the emissive triangles of the scene in the raster frame, by reservoir
// resampling in compute over the [[RayScene]] of the renderer (`shaders/restir.comp`).
//
// Each frame, a first dispatch finds the surface of every pixel by a camera ray, draws light
// candidates by power and reuses the reservoir the previous frame kept at the reprojected
// pixel; a second dispatch reuses the reservoirs of neighbors and shades the chosen sample
// through a shadow ray. The forward pass adds the result to the surface it shades when the
// distances agree.
//
// The surfaces alternate between two buffers, so that the first dispatch compares a pixel's
// surface with the one the previous frame saw there. The buffers follow the size of the frame,
// and the history restarts when it changes.
struct EmissiveLighting
{
    pipeline: PipelineHandle
    surfaces: [2] BufferHandle     // Surface of each pixel: this frame's and the previous one's.
    temporal: BufferHandle         // Reservoirs after the temporal reuse.
    history:  BufferHandle         // Reservoirs after the spatial reuse, which the next frame reuses.
    radiance: BufferHandle         // Light and distance of each pixel, which the forward pass reads.
    entries:  [5] Descriptor       // Entries of the two surface buffers, `temporal`, `history` and `radiance`.
    width:    u32
    height:   u32
    frame:    u32     // Frames since the history restarted.
    current:  u32     // Surface buffer of this frame.
    previousViewProjection: Matrix4x4

    // Recorder of the current frame's pass.
    pass: EmissiveLightingPass
}

impl EmissiveLighting
{
    const Shader = #include("shaders/restir.comp")

    // Texels of one surface, one reservoir and one radiance record.
    const SurfaceTexels   = 4_u64
    const ReservoirTexels = 2_u64

    // Reports whether `create` made the pass.
    mtd const isCreated()->bool => .pipeline.isValid()

    // Returns the compute stage of the pass.
    func source()->String
    {
        var result = String.from("#version 450\n")
        result += cast(string, RayScene.ShaderSource)
        result += cast(string, Shader)
        return result
    }

    // Compiles the pass on `device`.
    func create(device: IDevice)->EmissiveLighting fail
    {
        var result: #returntype
        let source = EmissiveLighting.source()
        result.pipeline = try device.createComputePipeline({shaders: {glslCompute: source},
                                                            pushConstantBytes: cast(u32, #sizeof(TraceConstants))})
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
        let pixels         = cast(u64, width) * height
        let sizes: [5] u64 = [SurfaceTexels, SurfaceTexels, ReservoirTexels, ReservoirTexels, 1]
        for i in 5
        {
            let buffer = try device.createBuffer(BufferDesc{size: pixels * sizes[i] * #sizeof(Vector4), usage: .Storage | .CopySource}, [])
            switch i
            {
            case 0, 1: .surfaces[i] = buffer
            case 2:    .temporal = buffer
            case 3:    .history = buffer
            default:   .radiance = buffer
            }

            .entries[i] = try device.createBufferDescriptor(buffer, 0, 0)
        }

        .width  = width
        .height = height
        .frame  = 0
    }

    // Returns the constants of this frame's dispatches over `scene`, and moves to the next
    // surface buffer.
    mtd advance(scene: *const RayScene, viewProjection: Matrix4x4)
    {
        .current                = 1 - .current
        .pass.pipeline          = .pipeline
        .pass.constants         = scene.constants()
        .pass.surfaces          = [.entries[.current].index, .entries[1 - .current].index]
        .pass.temporal          = .entries[2].index
        .pass.history           = .entries[3].index
        .pass.radiance          = .entries[4].index
        .pass.width             = .width
        .pass.height            = .height
        .pass.frame             = .frame
        .previousViewProjection = viewProjection
        .frame                  += 1
    }

    // Returns the previous frame's view projection, or `viewProjection` when the history is new.
    mtd const previous(viewProjection: Matrix4x4)->Matrix4x4 => .frame ? .previousViewProjection : viewProjection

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

        device.destroyBuffer(.temporal)
        device.destroyBuffer(.history)
        device.destroyBuffer(.radiance)
        .entries  = [{}, {}, {}, {}, {}]
        .surfaces = [{}, {}]
        .temporal = {}
        .history  = {}
        .radiance = {}
        .width    = 0
        .height   = 0
        .frame    = 0
    }
}

// Records the two dispatches of the emissive lighting.
struct EmissiveLightingPass
{
    pipeline:  PipelineHandle
    constants: TraceConstants
    surfaces:  [2] u32     // Entries of this frame's and the previous frame's surfaces.
    temporal:  u32
    history:   u32
    radiance:  u32
    width:     u32
    height:    u32
    frame:     u32
    buffers:   [5] GraphResource     // Surfaces of this frame and the previous one, temporal, history, radiance.
}

impl IRenderPass for EmissiveLightingPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.setPipeline(.pipeline)
        var constants = .constants
        let groupsX   = (.width + 7) / 8
        let groupsY   = (.height + 7) / 8

        constants.passTables = [.surfaces[0], .surfaces[1], .history, 0]
        constants.passParams = [.width, .height, .frame, .temporal]
        commands.setPushConstants(constants)
        commands.dispatch(groupsX, groupsY)

        // The second dispatch reads the surfaces and reservoirs of the first, and replaces the
        // history the first read; the graph orders the rest.
        for index in [0, 2, 3]
        {
            var barrier = Barrier.ofBuffer(graph.buffer(.buffers[index]), .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }

        constants.passTables = [.surfaces[0], .radiance, .temporal, 1]
        constants.passParams = [.width, .height, .frame, .history]
        commands.setPushConstants(constants)
        commands.dispatch(groupsX, groupsY)
    }
}
