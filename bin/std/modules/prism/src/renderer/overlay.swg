#global public

using Core, Core.Math

// What an overlay knows of the frame it draws into.
struct OverlayContext
{
    public
    {
        viewProjection:        Matrix4x4     // World to clip space, for row vectors.
        inverseViewProjection: Matrix4x4     // Clip to world space, for row vectors.
        eye:                   Vector3       // Camera position in world space.
        nearPlane:             f32           // Distance of the near clip plane from the camera.
        farPlane:              f32           // Distance of the far clip plane from the camera.
        exposure:              f32           // Exposure scale the scene color is stored with.
        width:                 u32           // Width of the scene color, in pixels.
        height:                u32           // Height of the scene color, in pixels.
        frameSlot:             u32           // Slot of the frame among those in flight, below `framesInFlight`.
        framesInFlight:        u32           // Frames the GPU may still be running; at least one.
        frameIndex:            u64           // Frames rendered before this one.
    }
}

// Draws over the opaque scene into its linear HDR color, tested against its depth.
//
// Overlays are what a caller adds to a frame without the renderer knowing what they are: editor
// grids, gizmos, debug geometry. Each overlay declares its own passes in the frame's render graph
// through an [[Prism.OverlayGraph]], with the buffers they read and write, so that the graph
// orders them, places their barriers and records them in parallel with the other passes. A
// [[Prism.Renderer]] declares them after the forward pass, overlay after overlay in the order
// given, and their draw passes keep the multisampled scene color and depth drawn so far. Their
// colors go through the frame's exposure and tone mapping: multiply linear radiance by
// [[Prism.OverlayContext.exposure]] and write it premultiplied by alpha, which the output pass
// reads as coverage. A frame without overlays declares no overlay pass.
//
// `declare` and `release` run on the thread that owns the device. Per-frame data an overlay writes
// for the GPU, such as a region of an upload buffer, is indexed by
// [[Prism.OverlayContext.frameSlot]]: when `declare` is called, the GPU has finished the last frame
// that used the same slot, so that data can be written again without waiting.
interface IRenderOverlay
{
    // Creates or updates what the overlay draws with, then declares its passes in `graph`.
    //
    // Fails, failing the frame, when the device cannot create a resource.
    mtd declare(device: IDevice, context: *const OverlayContext, graph: *OverlayGraph) fail

    // Releases what the overlay created on `device`.
    mtd release(device: IDevice)
}

// Records the GPU work of one pass an overlay declared in an [[Prism.OverlayGraph]].
//
// Passes are recorded by parallel jobs: `record` may run on a worker thread at the same time as
// the other passes of the frame, so it reads what `declare` prepared and writes only `commands`.
// The graph has recorded the barriers of the buffers the pass declared before it: the pass records
// none for them.
interface IOverlayRecorder
{
    // Records the pass into `commands`; a draw pass records inside the scene's pass, already begun.
    mtd record(commands: *CommandList)
}

// Names a pass an overlay declared in an [[Prism.OverlayGraph]].
struct OverlayPass
{
    id: GraphPass
}

// Names a buffer an overlay declared in an [[Prism.OverlayGraph]].
struct OverlayBuffer
{
    id: GraphResource
}

// How a pass of an overlay uses a buffer it declared.
enum OverlayBufferUsage
{
    StorageRead          // Read as storage, such as records that vertices pull.
    StorageWrite         // Read and written as storage, such as what a compute pass culls.
    IndirectArgument     // Read as the arguments of indirect draws or dispatches.
    VertexInput          // Read as vertex attributes or indices.
    UniformRead          // Read as constants.
}

// The part of a frame's render graph where overlays declare their passes.
//
// The graph lives for one call to [[Prism.IRenderOverlay.declare]] of each overlay. Accesses of a
// pass are declared right after the pass, before the next one.
#[Swag.NoCopy]
struct OverlayGraph
{
    graph:     *RenderGraph
    color:     GraphResource     // The scene color and depth draw passes keep.
    recorders: *Array!{OverlayRecorder}
}

impl OverlayGraph
{
    // Declares the caller's `buffer`, which enters and leaves the frame readable by every stage.
    mtd importBuffer(name: string, buffer: BufferHandle)->OverlayBuffer
    {
        return {.graph.importBuffer(name, buffer)}
    }

    // Declares a pass that draws into the scene color, tested against its depth, with `recorder`.
    mtd addDraw(name: string, recorder: IOverlayRecorder)->OverlayPass
    {
        let pass = .graph.addPass(name)
        .graph.read(pass, .color)
        .graph.write(pass, .color)
        .recorders.add(OverlayRecorder{recorder: recorder, color: .color})
        return {pass}
    }

    // Declares a compute pass recorded by `recorder`, such as one that culls what a draw pass
    // after it reads.
    //
    // The pass runs only when a later pass reads what it writes.
    mtd addCompute(name: string, recorder: IOverlayRecorder)->OverlayPass
    {
        let pass = .graph.addPass(name, .Compute)
        .recorders.add(OverlayRecorder{recorder: recorder})
        return {pass}
    }

    // Declares that `pass`, the last pass declared, uses `buffer` as `usage`.
    mtd use(pass: OverlayPass, buffer: OverlayBuffer, usage: OverlayBufferUsage)
    {
        var graphUsage: GraphUsage
        switch usage
        {
        case .StorageRead:      graphUsage = .StorageRead
        case .StorageWrite:     graphUsage = .StorageWrite
        case .IndirectArgument: graphUsage = .IndirectArgument
        case .VertexInput:      graphUsage = .VertexInput
        case .UniformRead:      graphUsage = .UniformRead
        }

        .graph.use(pass.id, buffer.id, graphUsage)
    }
}

// Records one pass of an overlay: a draw pass resumes the scene color around the overlay's draws.
internal struct OverlayRecorder
{
    recorder: IOverlayRecorder
    color:    GraphResource     // The scene color of a draw pass; invalid for a compute pass.
}

internal impl IRenderPass for OverlayRecorder
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if not .color.isValid()
        {
            .recorder.record(commands)
            return
        }

        commands.resumePass(graph.target(.color))
        .recorder.record(commands)
        commands.endPass()
    }
}
