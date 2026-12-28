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

// Side of the square of instances.
const Side = 320_u32

// Returns `Side` squared instances of a quad, the first `materials` of them each in a material of
// its own whose emission and base color a looping clip animates.
func litGrid(materials: u32)->Scene
{
    var result: #returntype
    result.materials.add(lambertian({0.5, 0.5, 0.5}))
    var clip: Animation
    for mesh in 0 to materials
    {
        var parts: Array!{Primitive}
        var part = primitiveOf(mesh)
        addQuad(ref part, {0, 0, 0}, {1, 0, 0}, {0, 1, 0})
        parts.add(#move part)
        placeMesh(ref result, #move parts)
        if not mesh
        {
            continue
        }

        // Every other material fades, so that its shadows follow the clip.
        let blends   = mesh % 2 == 0
        var material = lambertian({0.5, 0.5, 0.5})
        material.alphaMode = blends ? .Blend : .Opaque
        result.materials.add(#move material)
        var sampler = AnimationSampler{components: 4}
        sampler.times.add([0, 1])
        sampler.values.add([0.1, 0.2, 0.3, 0.2, 0.9, 0.8, 0.7, 0.9])
        clip.channels.add(AnimationChannel{mesh, .BaseColor, cast(u32, clip.samplers.count)})
        clip.samplers.add(#move sampler)
        var emission = AnimationSampler{components: 3}
        emission.times.add([0, 1])
        emission.values.add([0, 0, 0, 1, 1, 1])
        clip.channels.add(AnimationChannel{mesh, .Emissive, cast(u32, clip.samplers.count)})
        clip.samplers.add(#move emission)
    }

    for index in cast(u32, result.nodes.count) until Side * Side
    {
        result.nodes.add(Node{mesh: 0, translation: {cast(f32, index % Side) * 2, 0, cast(f32, index / Side) * 2}})
        result.roots.add(index)
    }

    if materials
    {
        result.animations.add(#move clip)
    }

    return result
}

func microseconds(watch: *const Time.Stopwatch)->f64
{
    return cast(f64, watch.elapsedTicks()) * 1_000_000 / cast(f64, Time.monotonicFrequency())
}

// Plays `materials` animated materials over a hundred thousand instances and returns the
// microseconds the fastest frame takes on each side, posing the world, then updating the material
// table and the traced scene, and the animated materials the renderer follows. A steady frame
// allocates nothing.
func measure(materials: u32)->struct {pose: f64, draw: f64, followed: u64, revision: u64}
{
    var scene           = litGrid(materials)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.globalIllumination.enabled = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    if materials
    {
        pose.players.add(AnimationPlayer{clip: 0})
    }

    // The device of the test records every write, which must not count.
    device.bufferWrites.reserve(1024)
    let context  = Swag.getContext()
    let previous = context.allocator
    var counting = CountingAllocator{inner: unwrap previous}
    context.allocator = ref counting
    defer context.allocator = previous

    var result: #returntype = {1e9, 1e9, 0, 0}
    var watch:  Time.Stopwatch
    for frame in 40
    {
        // The first frames grow the tables to their size.
        if frame == 8
        {
            counting.count = 0
        }

        watch.reset()
        watch.start()
        for ref player in pose.players
        {
            player.time = cast(f32, frame) / 60
        }

        pose.evaluate(ref world)
        watch.stop()
        result.pose = Math.min(result.pose, microseconds(ref watch))

        watch.reset()
        watch.start()
        renderer.applyWorldMaterials(ref world)
        renderer.rayScene.applyMaterials(ref renderer)
        renderer.rayScene.place(ref world)
        watch.stop()
        result.draw = Math.min(result.draw, microseconds(ref watch))
        expect renderer.uploadMaterialTable()
        expect renderer.rayScene.writeMaterials(gpu)
    }

    Swag.require(counting.count == 0, Format.toString("a steady frame of % materials allocates % times", materials, counting.count))
    result.followed = renderer.animatedMaterials.count
    result.revision = renderer.materialRevision
    return result
}

// Animated materials cost what they are, not what the world holds: a scene without them pays a
// comparison, and the cost of the others follows their number.
#[Swag.TestTag("stress")]
#test
{
    let counts: [3] u32 = [0, 16, 256]
    for count in counts
    {
        let time = measure(count)
        Console.printf("% animated materials among % instances: pose % us, tables % us per frame\n", count, Side * Side, time.pose, time.draw)
        if not count
        {
            // With none followed, a frame stops at a comparison: no table is read or written.
            Swag.require(time.followed == 0 and time.revision == 0, "a scene without animated materials pays for them")
            continue
        }
    }
}
