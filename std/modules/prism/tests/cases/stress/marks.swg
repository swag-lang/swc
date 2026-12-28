#global private

using Core, Core.Math

// Forwards to the default allocator and counts the requests that reserve memory.
struct CountingAllocator
{
    inner: Swag.IAllocator
    count: u64
}

impl Swag.IAllocator for CountingAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        discard Swag.atomicAdd(ref .count, 1)
        .inner.alloc(request)
    }

    mtd impl realloc(request: *Swag.AllocatorRequest)
    {
        discard Swag.atomicAdd(ref .count, 1)
        .inner.realloc(request)
    }

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        .inner.free(request)
    }
}

// Returns a square and `count` instances of a mesh of two lines around it, or of nothing.
func drawing(count: u32, marked: bool)->Scene
{
    var result: #returntype
    result.materials.add(lambertian({0.5, 0.5, 0.5}))
    var parts: Array!{Primitive}
    var square = primitiveOf(0)
    addQuad(ref square, {-1, -1, 0}, {2, 0, 0}, {0, 2, 0})
    parts.add(#move square)
    placeMesh(ref result, #move parts)
    var mesh: Mesh
    if marked
    {
        mesh.marks.add(linesOf([Vector3{0, 0, 0}, Vector3{1, 0, 0}, Vector3{1, 1, 0}], [0_u32, 1, 1, 2], 0))
    }

    result.meshes.add(#move mesh)
    var node = Node{mesh: 1}
    node.instances.reserve(count)
    for index in count
    {
        node.instances.add(Transform3{{cast(f32, index % 64) * 0.05, cast(f32, index / 64) * 0.001, 0.1}, Quaternion.Identity, {1, 1, 1}})
    }

    result.nodes.add(#move node)
    result.roots.add(1)
    return result
}

// Returns how many requests for memory `frames` steady frames of `count` instances make.
func steadyRequests(count: u32, marked: bool, frames: u32)->u64
{
    let scene           = drawing(count, marked)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.shadows.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let context  = Swag.getContext()
    let previous = context.allocator
    var counting = CountingAllocator{inner: unwrap previous}
    context.allocator = ref counting
    defer context.allocator = previous
    for frame in frames + 8
    {
        // The first frames grow the lists to their size. The device keeps what it records.
        if frame == 8
        {
            counting.count = 0
        }

        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        device.submissions.clear()
    }

    return counting.count
}

// The number of marks does not change how often a steady frame requests memory. A frame with some only
// adds what the recording device keeps of the pass that draws them.
#[Swag.TestTag("stress")]
#test
{
    let without = steadyRequests(256, false, 16)
    let few     = steadyRequests(1, true, 16)
    let many    = steadyRequests(256, true, 16)
    Swag.require(few == many and few - without <= 16 * 6, Format.toString("% requests without marks, % with one draw, % with 256", without, few, many))
}

// Culling a hundred thousand instances walks none of them when none has marks.
#[Swag.TestTag("stress")]
#test
{
    for marked in [false, true]
    {
        let scene           = drawing(100_000, marked)
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        var camera: OrbitCamera
        camera.fit(scene.bounds())
        let planes = CullPlanes.from(camera.viewMatrix().multiplied(camera.projectionMatrix(1)))
        var draws: Array!{MarkDraw}
        var best   = 1e9
        for _ in 24
        {
            var watch: Time.Stopwatch
            watch.start()
            renderer.marks.cull(ref world, planes, ref draws)
            watch.stop()
            best = Math.min(best, cast(f32, cast(f64, watch.elapsedTicks()) * 1_000_000 / cast(f64, Time.monotonicFrequency())))
        }

        // Without marks the cull stops before listing any instance.
        Swag.require(marked ? draws.count == 100_000 : draws.isEmpty() and renderer.marks.instances.isEmpty(),
                     Format.toString("% draws culled in % us", draws.count, best))
        Console.printf("% draws culled in % us\n", draws.count, best)
    }
}
