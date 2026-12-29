#global #[Swag.StrictSafety]
#global public
#global namespace Scatter

using Core, Core.Math, Core.Errors

// A receiver triangle in counterclockwise order as seen from its receiving side.
struct Triangle
{
    public
    {
        a, b, c: Vector3     // Corners in world or cell-local coordinates.
        density: f32 = 1     // Share of the layer density at this face, between zero and one.
    }
}

// A mesh reused by each placement that selects this prototype.
struct Prototype
{
    public
    {
        mesh:            u32  = NoMesh     // Index in the destination [[Prism.Scene.meshes]].
        weight:          f32  = 1          // Positive relative probability within the palette.
        minScale:        f32  = 1          // Positive minimum uniform scale.
        maxScale:        f32  = 1          // Maximum uniform scale, at least `minScale`.
        alignToNormal:   bool              // Aligns local +Y with the receiver face normal.
        randomYaw:       bool = true       // Turns around the chosen up axis over a full revolution.
        exclusionRadius: f32               // Horizontal radius at unit scale for [[Prism.Scatter.cookCell]].
    }
}

// Placement rules and budget for one receiver region.
struct Options
{
    public
    {
        density:      f32 = 1             // Expected placements per square world unit of accepted surface.
        seed:         u32                 // Phase and variation seed. Vary it across independent regions.
        maxInstances: u32 = 1_000_000     // Maximum placements this call may add, including zero.
        minUpDot:     f32 = 0             // Minimum dot product of the face normal and world +Y, in [-1, 1].
    }
}

// Optional measurement of preparation by [[Prism.Scatter.place]] or [[Prism.Scatter.cellPlacements]].
struct Profile
{
    public
    {
        dispatches:        u32      // Number of device batches, zero for native sampling.
        sampleNanoseconds: u64      // Sum of the timestamp intervals around the sampling dispatches.
        timed:             bool     // Whether the device provided the timestamp intervals.
        requested:         f64      // Rounded weighted placement count before the cap.
        emitted:           u32      // Placement count after the cap.
        planUs:            u64      // Host microseconds spent validating the palette and planning the weighted spans.
        prepareDeviceUs:   u64      // Host microseconds spent creating the device resources and pipeline.
        submitUs:          u64      // Host microseconds spent submitting the compute batches.
        waitUs:            u64      // Host microseconds spent waiting for batch completion.
        readbackUs:        u64      // Host microseconds spent making completed samples readable by the host.
        transformUs:       u64      // Host microseconds spent creating transforms, including sampling on the CPU path.
        cellUs:            u64      // Host microseconds spent converting placements to cell records.
        uploadedBytes:     u64      // Bytes of span data uploaded for compute sampling.
        readbackBytes:     u64      // Bytes of sample data copied back from compute sampling.
    }
}

// Copies the indexed triangles of a mesh into world space for use as a receiver.
//
// The result owns its corners and can be edited to assign density masks. Degenerate triangles
// are retained in index order. Fails if a primitive is deferred or has invalid indices.
func trianglesOf(mesh: *const Mesh, transform: Matrix4x4 = Matrix4x4.createIdentity())->Array!{Triangle} fail
{
    var result: #returntype
    for primitive in mesh.primitives
    {
        let indices   = primitive.indices.toSlice()
        let positions = primitive.positions.toSlice()
        if not primitive.deferred.isEmpty() or indices.count % 3 != 0
        {
            fail BadParameterError{"A scatter receiver needs resident indexed triangles"}
        }

        for triangle in indices.count / 3
        {
            let first = triangle * 3
            let a     = indices[first]
            let b     = indices[first + 1]
            let c     = indices[first + 2]
            if a >= positions.count or b >= positions.count or c >= positions.count
            {
                fail BadParameterError{"A scatter receiver index exceeds its vertex count"}
            }

            result.add({transform.transformPoint(positions[a]),
                        transform.transformPoint(positions[b]),
                        transform.transformPoint(positions[c])})
        }
    }

    return result
}

// Adds deterministic mesh placements to `scene` and returns their count.
//
// Each used prototype adds one root with compact [[Prism.Node.instances]]. Its geometry and
// materials stay shared with the source mesh. Placement is stratified by weighted surface area,
// with a low-discrepancy sequence on each triangle. Reordering the triangle list produces the
// same placements. When the budget is reached, the whole region is thinned proportionally.
// Degenerate faces and zero-density regions add nothing.
//
// `device` optionally samples the placements in compute. It must support
// compute and storage buffers and be used from its submission thread. This cooking call waits
// for the samples before publishing the nodes. An omitted device samples on the CPU. Identical
// inputs produce the same placements through either path. `profile`, when present, receives
// preparation timings, counts and device transfers. Failure leaves both outputs unchanged.
func place(scene: *Scene, triangles: [..] const Triangle, prototypes: [..] const Prototype, options: Options = {}, device: maybe IDevice = null, profile: maybe *Profile = null)->u32 fail
    where ends scene.nodes
    where ends scene.roots
{
    var batch = try buildPlacements(scene, triangles, prototypes, options, device, profile != null)

    // A root without placements would draw one copy of its mesh at the origin.
    var used = 0_u64
    for node in batch.nodes where not node.instances.isEmpty()
    {
        used += 1
    }

    if scene.nodes.count + used > Swag.U32.Max
    {
        fail BadParameterError{"Scatter nodes exceed the scene index range"}
    }

    scene.nodes.reserve(scene.nodes.count + used)
    scene.roots.reserve(scene.roots.count + used)
    for ref node in batch.nodes where not node.instances.isEmpty()
    {
        scene.roots.add(cast(u32, scene.nodes.count))
        scene.nodes.add(#move node)
    }

    if let result = profile
    {
        deref result = batch.profile
    }

    return batch.count
}

// Generates cell-local placements for [[Prism.WorldStreaming.prefetchCell]].
//
// `catalog` supplies the prototype meshes and stays unchanged. `triangles` are relative to the
// cell origin. The result owns its transforms and can be saved with the cell or passed to the
// streamer. The placement rules, optional device, profiling and errors are as in [[Prism.Scatter.place]].
func cellPlacements(catalog: *const Scene, triangles: [..] const Triangle, prototypes: [..] const Prototype, options: Options = {}, device: maybe IDevice = null, profile: maybe *Profile = null)->Array!{StreamCellPlacement} fail
{
    var batch = try buildPlacements(catalog, triangles, prototypes, options, device, profile != null)
    var clock: Time.Stopwatch
    if profile
    {
        clock.restart()
    }

    var result: #returntype
    result.reserve(batch.count)
    for node in batch.nodes
    {
        for placement in node.instances
        {
            result.add({node.mesh, placement.toMatrix4x4()})
        }
    }

    if let measured = profile
    {
        batch.profile.cellUs = clock.elapsedMicroseconds()
        deref measured       = batch.profile
    }

    return result
}

private struct PlacementBatch
{
    nodes:   Array!{Node}
    count:   u32
    profile: Profile
}

internal func validatePlacementOptions(options: Options) fail
{
    if not Math.isFinite(options.density) or
       options.density < 0 or
       not Math.isFinite(options.minUpDot) or
       options.minUpDot < -1 or
       options.minUpDot > 1
    {
        fail BadParameterError{"Scatter density or slope limit is out of range"}
    }
}

private func buildPlacements(scene: *const Scene, triangles: [..] const Triangle, prototypes: [..] const Prototype, options: Options, device: maybe IDevice, measure: bool)->PlacementBatch fail
{
    var clock: Time.Stopwatch
    if measure
    {
        clock.restart()
    }

    try validatePlacementOptions(options)
    let palette = try Palette.create(scene, prototypes)
    var plan    = try Plan.create(triangles, options)
    var batch: PlacementBatch
    batch.count = plan.count
    if measure
    {
        batch.profile.planUs    = clock.elapsedMicroseconds()
        batch.profile.requested = plan.requested
        batch.profile.emitted   = plan.count
    }

    if not plan.count
    {
        return batch
    }

    batch.nodes.resize(prototypes.count)
    for prototype, index in prototypes
    {
        let node = ref batch.nodes[index]
        node.mesh = prototype.mesh
        node.instances.reserve(cast(u64, Math.ceil(plan.count * palette.share(index))))
    }

    if let sampler = device
    {
        try plan.sampleOnDevice(sampler, ref palette, batch.nodes.toSlice(), ref batch.profile, measure)
    }
    else
    {
        if measure
        {
            clock.restart()
        }

        plan.appendSamples(ref palette, batch.nodes.toSlice(), plan.count, [])
        if measure
        {
            batch.profile.transformUs = clock.elapsedMicroseconds()
        }
    }

    return batch
}
