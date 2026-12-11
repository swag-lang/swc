#global public

using Core

// How the GPU uses a resource at a point of a command list.
//
// A state is a promise about the accesses that follow: which units read or write the resource,
// and, for an image, the memory layout they need. A [[Prism.Barrier]] moves a resource from one
// state to another, waiting for the accesses of the first and making their writes visible to the
// second. Resources start in a resting state: `ShaderRead` for a texture, `ColorTarget` and
// `DepthWrite` for the images of a target, `AnyRead` for a buffer of device or upload memory and
// `CopyDest` for one of readback memory.
enum ResourceState
{
    Undefined           // Content discarded; only as the state before a barrier.
    VertexInput         // Read as vertex attributes or indices.
    UniformRead         // Read as a uniform buffer by the stages of the barrier.
    IndirectArgument    // Read as the arguments of indirect draws and dispatches.
    ShaderRead          // Sampled or read as storage by the stages of the barrier.
    ShaderWrite         // Read and written as storage by the stages of the barrier.
    ColorTarget         // Drawn into as the color image of a pass.
    DepthWrite          // Tested and written as the depth image of a pass.
    DepthRead           // Tested as a depth image, or sampled, without writes.
    CopySource          // Read by a copy.
    CopyDest            // Written by a copy, or by building mip levels.
    AnyRead             // Every read state at once, for every stage: the resting state of buffers.
}

impl ResourceState
{
    // Reports whether the state lets the GPU write the resource.
    func isWrite(me)->bool
    {
        switch me
        {
        case .ShaderWrite, .ColorTarget, .DepthWrite, .CopyDest:
            return true
        default:
            return false
        }
    }
}

// Shader stages a barrier waits for or makes writes visible to.
#[Swag.EnumFlags]
enum ShaderStages
{
    All = 0     // Every stage; the value of a barrier that names none.
    Vertex      // The vertex stage.
    Fragment    // The fragment stage.
    Compute     // The compute stage.
}

// Image of a target a barrier applies to.
enum TargetAspect
{
    Color       // The color image, resolved when the target has several samples.
    Depth       // The depth image.
}

// Kind of resource a [[Prism.Barrier]] names.
enum BarrierResource
{
    Buffer
    Texture
    Target
}

// Moves one resource from one state to another, recorded with [[Prism.CommandList.barrier]].
//
// `before` is the state the resource is in when the barrier runs, and `after` the state the
// following commands need. The barrier waits for the accesses of `before`; with `discardContent`, the
// content need not survive it, which lets an explicit backend skip a layout conversion. A
// `before` of `Undefined` discards the content and waits for nothing: only for a resource no
// earlier command used. `beforeStages` and `afterStages`
// narrow a shader state to the stages that use it. A barrier on a texture covers `levelCount`
// levels from `level` and `faceCount` faces from `face`; zero counts cover every remaining one.
//
// A barrier whose `fromQueue` differs from its `toQueue` transfers the resource between queues:
// it is recorded twice, at the end of the last list on `fromQueue` that uses the resource and at
// the start of the first list on `toQueue`, whose submission waits for the first. Two barriers
// with the same state on both sides still order the accesses: a write after a write, or the
// passes that draw into one target one after the other.
struct Barrier
{
    public
    {
        resource:       BarrierResource
        buffer:         BufferHandle             // Buffer of a `Buffer` barrier.
        texture:        TextureHandle            // Texture of a `Texture` barrier.
        target:         TargetHandle             // Target of a `Target` barrier.
        aspect:         TargetAspect = .Color    // Image of the target.
        before:         ResourceState            // State before the barrier.
        after:          ResourceState            // State after the barrier.
        beforeStages:   ShaderStages = .All      // Stages of a shader state before the barrier.
        afterStages:    ShaderStages = .All      // Stages of a shader state after the barrier.
        level:          u32                      // First mip level of a texture.
        levelCount:     u32                      // Mip levels of a texture, zero for every remaining one.
        face:           u32                      // First cube face of a texture.
        faceCount:      u32                      // Cube faces of a texture, zero for every remaining one.
        fromQueue:      QueueKind = .Graphics    // Queue that used the resource before.
        toQueue:        QueueKind = .Graphics    // Queue that uses it after.
        discardContent: bool                     // Whether the content before the barrier may be lost.
    }
}

impl Barrier
{
    // Returns a barrier on every level and face of `texture`.
    func ofTexture(texture: TextureHandle, before, after: ResourceState)->Barrier => {resource: .Texture, texture: texture, before: before, after: after}

    // Returns a barrier on one image of `target`.
    func ofTarget(target: TargetHandle, aspect: TargetAspect, before, after: ResourceState)->Barrier
    {
        return {resource: .Target, target: target, aspect: aspect, before: before, after: after}
    }

    // Returns a barrier on the whole of `buffer`.
    func ofBuffer(buffer: BufferHandle, before, after: ResourceState)->Barrier => {resource: .Buffer, buffer: buffer, before: before, after: after}

    // Reports whether the barrier transfers its resource between two queues.
    mtd const isQueueTransfer()->bool => .fromQueue != .toQueue

    // Returns the id of the handle the barrier names.
    mtd const resourceId()->u32
    {
        switch .resource
        {
        case .Buffer:  return .buffer.id
        case .Texture: return .texture.id
        case .Target:  return .target.id
        }
    }
}
