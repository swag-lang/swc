#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Side of the instance grid.
const Side = 64_u32

// Returns a scene placing one triangle mesh on every point of a grid of `Side` cubed nodes.
func instanceGrid()->Scene
{
    var result:    #returntype
    var primitive: Primitive
    let corners:   [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices:   [3] u32     = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    for index in Side * Side * Side
    {
        let x = index % Side
        let y = (index / Side) % Side
        let z = index / (Side * Side)
        result.nodes.add(Node{mesh: 0, translation: {x * 2.0, y * 2.0, z * 2.0}})
        result.roots.add(cast(u32, index))
    }

    return result
}

// A quarter million instances of which 64 nodes move every frame: refreshing the world, writing
// the draw table and keeping the previous transforms cost what the moved nodes cost, not what
// the grid costs. The times per frame are printed.
#[Swag.TestTag("stress")]
#test
{
    const Frames = 16
    const Moved  = 64

    var scene           = instanceGrid()
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)

    // The fastest of a few extractions, on a shared machine.
    var world: RenderWorld
    var watch: Time.Stopwatch
    var extractUs = Swag.U64.Max
    for _ in 3
    {
        watch.reset()
        watch.start()
        world.extract(ref scene)
        watch.stop()
        extractUs = Math.min(extractUs, watch.elapsedMicroseconds())
    }

    let extracted = cast(f64, extractUs) / 1000
    expect renderer.uploadDrawTable(ref world)
    renderer.temporal.finish(ref world)

    var refreshUs, uploadUs, temporalUs, bytes: u64
    var moved: [Moved] u32
    for frame in Frames
    {
        for index in Moved
        {
            moved[index] = cast(u32, index * 4096 + frame * 7)
            scene.nodes[moved[index]].translation.y += 1
        }

        watch.reset()
        watch.start()
        Swag.require(world.refresh(ref scene, moved) == Moved)
        watch.stop()
        refreshUs += watch.elapsedMicroseconds()

        let writes = device.bufferWrites.count
        watch.reset()
        watch.start()
        expect renderer.uploadDrawTable(ref world)
        watch.stop()
        uploadUs += watch.elapsedMicroseconds()
        for write in device.bufferWrites[writes until device.bufferWrites.count]
        {
            bytes += write.size
        }

        watch.reset()
        watch.start()
        renderer.temporal.finish(ref world)
        watch.stop()
        temporalUs += watch.elapsedMicroseconds()

        for slot in moved
        {
            let instance = world.instanceOf(slot)
            requireMatrix(matrixOf(renderer.drawTable().records[instance.slot].model), world.transforms[instance.slot], 0)
            requireMatrix(renderer.temporal.previousTransforms[instance.slot], world.transforms[instance.slot], 0)
        }
    }

    Console.printf("render world of % instances, % moved nodes per frame: extract % ms, refresh % ms, draw table % ms (% bytes), previous transforms % ms per frame\n",
                   world.instanceCount(),
                   Moved,
                   extracted,
                   cast(f64, refreshUs) / Frames / 1000,
                   cast(f64, uploadUs) / Frames / 1000,
                   bytes / Frames,
                   cast(f64, temporalUs) / Frames / 1000)
}
