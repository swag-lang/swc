#global private

using Core, Core.Math, Core.Errors

// Gusts travel coherently, with a transverse variation and sub-meter detail far from the origin.
#test
{
    let wind     = WindField{velocity: {6, 0, 0}, gustSpeed: 3, gustPeriod: 4, gustWavelength: 12}
    let sample   = expect wind.sample(3_000_000_000, 0, 12, 0)
    let advected = expect wind.sample(3_000_000_003, 0, 12, 1)
    let nearby   = expect wind.sample(3_000_000_001, 0, 12, 0)
    let across   = expect wind.sample(3_000_000_000, 0, 14, 0)
    Swag.require(sample.isEqualEpsilon(advected, 1e-5))
    Swag.require(not sample.isEqualEpsilon(nearby, 1e-3) and not sample.isEqualEpsilon(across, 1e-3))
    let invalid = WindField{gustSpeed: 1}
    requireError(try invalid.sample({}, 0), BadParameterError)
}

// A streamed tree uses the same wind before and after a rebase. Repeated samples do not drift.
// A moved tree enters the moving-caster set, and moving beyond the animation range restores it.
#test
{
    let cell                           = WorldCell{900_000_000, -13}
    let next                           = WorldCell{cell.x + 1, cell.z}
    let place: [1] StreamCellPlacement = [{0, Matrix4x4.createTranslation({2, 0, 6})}]
    let cells: [1] WorldPack.Cell      = [{cell, place}]
    var files                          = documentFiles()
    let path                           = writeWorldPack(ref files, "wind.swagpack", 8, 92, cells: cells)
    let pack                           = expect WorldPack.open(path.toString())

    var backend: RecordingDevice
    let gpu:     IDevice = ref backend
    var renderer         = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    var scene:   Scene
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var stream = expect WorldStreaming.create(ref renderer, ref world)
    let mount  = expect stream.mountPack(ref pack)
    expect stream.setGridOrigin(cell, 32)
    var placements = expect pack.loadCell(cell, mount.firstMesh)
    expect stream.prefetchCell(cell, #move placements)
    Swag.require(stream.setVisible(cell.id(), true))
    expect world.setWind({velocity: {5, 0, 1}, gustSpeed: 2})
    expect stream.setMeshWindSway(mount.firstMesh, 0.014)
    let upright = Vector3{0, 1, 0}
    let anchor  = world.transforms[0].transformPoint({})
    let point   = world.transforms[0].transformPoint(upright)

    expect stream.advanceWind(2, anchor, 12)
    let bent = world.transforms[0].transformPoint(upright)
    Swag.require(bent != point and world.isMoving(0) and world.transforms[0].transformPoint({}) == anchor)
    expect stream.advanceWind(2, anchor, 12)
    Swag.require(world.transforms[0].transformPoint(upright) == bent)

    expect stream.setGridOrigin(next, 32)
    let shift = Vector3{32, 0, 0}
    expect stream.advanceWind(2, anchor - shift, 12)
    Swag.require((world.transforms[0].transformPoint(upright) + shift).isEqualEpsilon(bent, 1e-5))
    expect stream.advanceWind(3, {100, 0, 100}, 12)
    Swag.require(world.transforms[0].transformPoint(upright) + shift == point)
    Swag.require(stream.remove(cell.id()) and world.instanceCount() == 0)
}
