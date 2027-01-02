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

// A GPU sample and the CPU field describe the same wind on either side of a grid rebase.
#test
{
    let field  = WindField{velocity: {5, 0, 2}, gustSpeed: 3}
    let first  = expect field.prepareSample(3_000_000_000, 0, 128, 2.5)
    let second = expect field.prepareSample(3_000_000_032, 0, 96, 2.5)
    let a      = first.sample({33, 2, 4})
    let b      = second.sample({1, 2, 36})
    let direct = expect field.sample(3_000_000_033, 2, 132, 2.5)
    Swag.require(a.isEqualEpsilon(b, 1e-5) and a.isEqualEpsilon(direct, 1e-5))
}

#test
{
    // Copies share steady air and mesh vertices, while their roots set the phase.
    let air                   = WindField{velocity: {6, 0, 0}}
    let range:  Shading.F32x4 = [0, 1, 0.25, 0.5]
    let corner: Shading.F32x3 = [0.25, 0.8, 0.37]
    let first                 = expect air.prepareSample(3_000_000_000, 0, 128, 2.5)
    let model                 = columnsOf(Matrix4x4.createTranslation({33, 2, 4}))
    let original              = Shading.windBend(first.values, range, model, corner)
    var varied                = false
    for x in [34_f32, 35]
    {
        let copy   = columnsOf(Matrix4x4.createTranslation({x, 2, 4}))
        let nearby = Shading.windBend(first.values, range, copy, corner)
        varied = varied or (vector3Of(original.offset) - vector3Of(nearby.offset)).length() > 0.02
    }

    Swag.require(varied)

    let second  = expect air.prepareSample(3_000_000_032, 0, 96, 2.5)
    let shifted = columnsOf(Matrix4x4.createTranslation({1, 2, 36}))
    let rebased = Shading.windBend(second.values, range, shifted, corner)
    Swag.require(vector3Of(original.offset).isEqualEpsilon(vector3Of(rebased.offset), 1e-4))
    Swag.require(vector3Of(original.leafSlope).isEqualEpsilon(vector3Of(rebased.leafSlope), 2e-4))
    let root = Shading.windBend(first.values, range, model, [0.1, 0, 0.2])
    Swag.require(vector3Of(root.offset) == Vector3.Zero)
}

// Only the shading slopes fade when the flutter wavelength becomes too fine to resolve.
#test
{
    let projection = Matrix4x4.createPerspective(Math.ConstF32.Pi * 0.5, 1, 0.1, 300)
    let ray        = columnsOf(projection.inverted())[1].xyz
    let wave       = Shading.LeafWindWave
    let nearby     = Shading.flutterSlopeWeight(wave, ray, 15, 600)
    let middle     = Shading.flutterSlopeWeight(wave, ray, 50, 600)
    let far        = Shading.flutterSlopeWeight(wave, ray, 120, 600)
    Swag.require(nearby == 1 and middle > 0 and middle < 1 and far == 0)
    Swag.require(Shading.flutterSlopeWeight(wave * 0.5, ray, 120, 600) > far)

    let orthographic = Matrix4x4.createOrthographic(-100, 100, -100, 100, 0.1, 300)
    let orthoRay     = columnsOf(orthographic.inverted())[1].xyz
    Swag.require(Shading.flutterSlopeWeight(wave, orthoRay, 1, 600) == 0)
    Swag.require(Shading.flutterSlopeWeight(wave, orthoRay, 1, 2400) == 1)

    let air     = WindField{velocity: {6, 0, 0}}
    let sample  = expect air.prepareSample(0, 0, 0, 0.3)
    let model   = columnsOf(Matrix4x4.createIdentity())
    let bend    = Shading.windBend(sample.values, [0, 1, 0.25, 0.5], model, [0.2, 0.8, 0.4])
    var shading = bend
    shading.leafSlope *= far
    Swag.require(Swag.vecAll(shading.offset == bend.offset))
    Swag.require(Swag.vecAll(shading.branchSlope == bend.branchSlope))
    Swag.require(Swag.vecAny(shading.normal([0, 1, 0]) != bend.normal([0, 1, 0])))
}

// An uploaded wind profile expands bounds and marks a moving caster without changing the model.
#test
{
    var scene:     Scene
    var primitive: Primitive
    primitive.positions.add([Vector3{0, 0, 0}, {1, 0, 0}, {0, 2, 0}])
    primitive.indices.add([0_u32, 1, 2])
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    var world: RenderWorld
    world.extract(ref scene)
    let rest   = Matrix4x4.createIdentity()
    let handle = world.add(0, rest)
    let before = world.boxes[handle.slot]
    expect world.setWind({velocity: {3, 0, 0}, gustSpeed: 2})
    expect world.setMeshWind(0, {0.5, 0.125})
    Swag.require(world.boxes[handle.slot].extent == before.extent + Vector3{0.625, 0.625, 0.625})
    Swag.require(world.isMoving(handle.slot) and world.transforms[handle.slot] == rest)
    let revision = world.placementRevision
    expect world.setWindTime(0.75)
    Swag.require(world.placementRevision == revision and world.transforms[handle.slot] == rest)

    var handoff: WorldHandoff
    var mirror:  RenderWorld
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    expect world.setWindTime(1.75)
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.windSeconds == 1.75 and mirror.meshWindResponse(0).branchBend == 0.5)
    Swag.require(mirror.isMoving(handle.slot))
    expect world.setMeshWind(0, {})
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    Swag.require(not mirror.isMoving(handle.slot) and mirror.boxes[handle.slot].extent == before.extent)
}

// The surfaces of the meshes that answer to the wind have a resolve of their own, and the still ones one without its code.
#test
{
    var backend: RecordingDevice
    let gpu:     IDevice = ref backend
    var renderer         = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    var scene:   Scene
    for _ in 2
    {
        var primitive: Primitive
        primitive.positions.add([Vector3{0, 0, 0}, {1, 0, 0}, {0, 2, 0}])
        primitive.indices.add([0_u32, 1, 2])
        var mesh: Mesh
        mesh.primitives.add(#move primitive)
        scene.meshes.add(#move mesh)
    }

    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    renderer.applyWorldWind(ref world)
    Swag.require(not renderer.primitives[0].sways and not renderer.primitives[1].sways)
    expect world.setMeshWind(1, {0.5, 0.125})
    renderer.applyWorldWind(ref world)
    Swag.require(not renderer.primitives[0].sways and renderer.primitives[1].sways)

    var still = ShaderKey.forPass(renderer.primitives[0].key, .VisibilityResolve, false, false)
    var bent  = still
    bent.wind = true
    Swag.require(not still.matches(bent) and bent.sharesLook(still) and not still.sharesLook(bent))
    let stillStages = surfaceStages(still, false, false, true, false, false, capture: true)
    let bentStages  = surfaceStages(bent, false, false, true, false, false, capture: true)
    Swag.require(stillStages.fragment != bentStages.fragment)

    var cache: PipelineCache
    let index = cache.add(still, {})
    Swag.require(cache.find(still) == index and cache.find(bent) == PipelineCache.Missing)
}
