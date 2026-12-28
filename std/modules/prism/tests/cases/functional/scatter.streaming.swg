#global private

using Core, Core.Math, Core.Errors

// Cook two scatter cells into independent placement resources beside their shared mesh and texture.
// Fetch the cells in a different order than they were written, then shift the live grid and retire them.
#test
{
    const Left                              = WorldCell{-11, 24}
    const Right                             = WorldCell{-10, 24}
    const Empty                             = WorldCell{-9, 24}
    const Ground:     [1] Scatter.Triangle  = [{{1, 0, 1}, {1, 0, 5}, {5, 0, 1}}]
    const Prototypes: [1] Scatter.Prototype = [{mesh: 0, minScale: 0.6, maxScale: 1.4}]

    var catalog: Scene
    catalog.meshes.add({})
    let left  = expect Scatter.cellPlacements(ref catalog, Ground, Prototypes, {density: 3, seed: 1})
    let right = expect Scatter.cellPlacements(ref catalog, Ground, Prototypes, {density: 5, seed: 2})
    let authored: [3] WorldPack.Cell = [{Left, left.toSlice()}, {Right, right.toSlice()}, {Empty, []}]
    var files = documentFiles()
    let path  = writeWorldPack(ref files, "scattered.swagpack", 8, 92, cells: authored)
    let pack  = expect WorldPack.open(path.toString())
    Swag.require(pack.index.resourceCount() == 3 and pack.scene.images[0].pixels.isEmpty())
    Swag.require(pack.scene.meshes[0].primitives[0].positions.isEmpty())
    let missing = expect pack.loadCell(Empty)
    Swag.require(missing.isEmpty())
    requireError(try pack.loadCell(Right, maxPlacements: 10), InvalidFormatError)

    var reader: WorldPackCellReader
    reader.open(ref pack, 1)
    Swag.require(not (expect reader.request(Empty, 1)).isValid())
    requireError(try reader.request(Right, 1, maxPlacements: 10), InvalidFormatError)
    let discarded = expect reader.request(Left, 1)
    reader.cancel(discarded)
    let requested = expect reader.request(Right, 2)
    var finished: Array!{Streaming.Request}
    for _ in 2000
    {
        reader.pump(ref finished)
        if finished.count
        {
            break
        }

        Threading.Thread.sleep(1_ms)
    }

    Swag.require(finished.count == 1 and finished[0] == requested)
    let async = expect reader.take(requested)
    Swag.require(async.count == right.count)
    requireError(try reader.take(requested), BadParameterError)
    for placement, index in async
    {
        Swag.require(placement.mesh == 1 and placement.transform == right[index].transform)
    }

    var backend: RecordingDevice
    let gpu:     IDevice = ref backend
    var renderer         = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref catalog)
    var world: RenderWorld
    world.extract(ref catalog)
    var streamer = expect WorldStreaming.create(ref renderer, ref world)
    let mount    = expect streamer.mountPack(ref pack)
    Swag.require(mount.firstMesh == 1 and mount.meshCount == 1)
    expect streamer.setGridOrigin(Left, 8)
    var readRight = expect pack.loadCell(Right, mount.firstMesh)
    var readLeft  = expect pack.loadCell(Left, mount.firstMesh)
    Swag.require(readRight.count == 40 and readLeft.count == 24)
    for value, index in readLeft
    {
        Swag.require(value.mesh == mount.firstMesh)
        Swag.require(value.transform.transformPoint(Vector3.Zero) == left[index].transform.transformPoint(Vector3.Zero))
    }

    let leftCount  = readLeft.count
    let rightCount = readRight.count
    expect streamer.prefetchCell(Right, #move readRight)
    expect streamer.prefetchCell(Left, #move readLeft)
    Swag.require(world.instanceCount() == 0)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.target   = {4, 0, 4}
    camera.distance = 12
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool =>
                  r.meshStreamingStats().resident == 1 and r.imageStreamingStats().drawable == 1)
    Swag.require(streamer.isReady(Left.id()) and streamer.isReady(Right.id()))
    Swag.require(streamer.setVisible(Right.id(), true) and streamer.setVisible(Left.id(), true))
    Swag.require(world.instanceCount() == leftCount + rightCount)
    Swag.require(world.transforms[0].transformPoint(Vector3.Zero) == right[0].transform.transformPoint(Vector3.Zero) + Vector3{8, 0, 0})
    expect streamer.setGridOrigin(Right, 8)
    Swag.require(world.transforms[0].transformPoint(Vector3.Zero) == right[0].transform.transformPoint(Vector3.Zero))

    Swag.require(streamer.remove(Left.id()) and world.instanceCount() == rightCount)
    Swag.require(renderer.meshStreamingStats().active == 1 and renderer.imageStreamingStats().active == 1)
    Swag.require(streamer.remove(Right.id()) and world.instanceCount() == 0)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool =>
                  r.meshStreamingStats().resident == 0 and r.imageStreamingStats().resident == 0)
    Swag.require(renderer.meshStreamingStats().active == 0 and renderer.imageStreamingStats().active == 0)
}
