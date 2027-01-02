#global private

using Core, Core.Math

func requireOcclusionFrame(actual, reference: *const Pixel.Image)
{
    Swag.require(actual.width == reference.width and
                 actual.height == reference.height and
                 actual.pixelFormat == reference.pixelFormat and
                 actual.pixels.toSlice() == reference.pixels.toSlice(),
                 "camera draw culling changed the rendered frame")
}

// Visibility is written by the frame. The worker applies that sample to its image records later.
func hasImageDemand(images: *const ImageStreaming, index: u32)->bool
{
    if let planner = images.planner
    {
        let demand = planner.demand[index]
        return demand.frame != 0 and demand.frame == planner.demandFrame
    }

    return images.images[index].demand > UnseenDemand
}

// One camera sees an opaque wall and one sees a different cell. A visible mesh beats the
// hidden cell's ready texture under the device ceiling. Both cameras reuse recent depth
// while moving. A teleport discards only the affected camera's depth, including on return.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB    = 1024 * 1024_u64
    const Budget = 64 * MiB
    const HiddenInstances = 64
    var files = documentFiles()
    let house = expect WorldPack.open(writeWorldPack(ref files, "house.swagpack", 1536, 40).toString())
    let hill  = expect WorldPack.open(writeWorldPack(ref files, "hill.swagpack", 1536, 100).toString())
    let coast = expect WorldPack.open(writeWorldPack(ref files, "coast.swagpack", 1536, 220).toString())

    let device = openTestDevice({validation: true, shaderFallbacks: false, memoryBudget: Budget, renderMemoryReserve: 4 * MiB})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let front        = expect gpu.createTarget({width: 64, height: 64})
    let side         = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(front)
    defer gpu.destroyTarget(side)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    var scene    = texturedSquares(3, {})
    for ref material in scene.materials
    {
        material.setTexture(.BaseColor, {})
    }

    scene.materials[1].alphaMode   = .Mask
    scene.materials[1].baseColor.w = 0
    scene.materials[2].alphaMode   = .Blend
    scene.materials[2].baseColor   = {0.1, 0.1, 0.1, 0.3}
    scene.nodes[0].translation     = {0, 0, 1.75}
    scene.nodes[0].scale           = {2, 2, 1}
    scene.nodes[1].translation     = {0, 1200, 0}
    scene.nodes[2].translation     = {0, 1200, 0}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)

    let settings = RenderSettings{mode: .Neutral, samples: 1, toneMapper: .Clamp}
    let camera   = OrbitCamera{distance: 4, sceneRadius: 20}
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: front, settings: settings},
        {view: renderer.createView(), camera: camera, target: side,  settings: settings}]
    views[1].camera.target.x = 1600
    expect renderer.renderViews(ref world, views)
    discard expect Prism.readTarget(gpu, side)

    let first        = expect cells.mountPack(ref house)
    let second       = expect cells.mountPack(ref hill)
    let fillerSize   = Budget - device.stats().allocatedBytes - 9 * MiB
    let filler       = expect gpu.createBuffer(BufferDesc{size: fillerSize, usage: .Storage}, [])
    let startDenials = device.stats().budgetDenials

    renderer.setMeshPriority(second.firstMesh, 0)
    renderer.setImagePriority(1, 0)
    var hidden: [HiddenInstances] StreamCellPlacement
    let scale = Matrix4x4.createScale({0.35, 0.35, 1})
    for index in HiddenInstances
    {
        let x        = cast(f32, index % 8) * 0.08 - 0.28
        let y        = cast(f32, index / 8) * 0.08 - 0.28
        let position = Matrix4x4.createTranslation({x, y, cast(f32, index) * 0.002})
        hidden[index] = {first.firstMesh, scale.multiplied(position)}
    }

    expect cells.prefetch(0, hidden)
    expect cells.prefetch(1, [StreamCellPlacement{second.firstMesh, Matrix4x4.createTranslation({1600, 0, 0})}])
    cells.setVisible(0, true)
    cells.setVisible(1, true)

    let frontState = unwrap renderer.views[views[0].view.slot - 1].state
    let sideState  = unwrap renderer.views[views[1].view.slot - 1].state
    let images     = unwrap renderer.imageStreaming
    let meshes     = unwrap renderer.meshStreaming
    let occludes   = func|renderer = ref renderer, world = ref world, views = ref views, device, side, startDenials|()->bool
    {
        expect renderer.renderViews(world, deref views)
        let gpu: Prism.IDevice = device
        discard expect Prism.readTarget(gpu, side)
        let state = unwrap renderer.views[(deref views)[0].view.slot - 1].state
        return state.occlusion.hidden == HiddenInstances and
               device.stats().budgetDenials > startDenials and
               renderer.meshStreaming!.meshes[0].whole
    }

    Threading.waitUntil("the wall occludes every hidden instance while the image is refused", occludes)

    // A surface enters the picture with its textures, and an occluded one never asks for them:
    // the hidden instances are let in without theirs, so the camera can count what it culls.
    for ref state in renderer.materials
    {
        state.texturesReady = true
    }

    expect renderer.renderViews(ref world, views)

    Swag.require(frontState.occlusion.usable and frontState.occlusion.hidden == HiddenInstances)
    Swag.require(sideState.occlusion.usable and sideState.occlusion.hidden == 0)
    Swag.require(not hasImageDemand(images, 0) and streamed(ref renderer, 0).residentBytes == 0)
    let beforeCull = device.stats().drawnInstances
    expect renderer.renderViews(ref world, views)
    let withCull = device.stats().drawnInstances - beforeCull
    Swag.require(frontState.occludedDraws == HiddenInstances and sideState.occludedDraws == 0)
    let culledFront = expect Prism.readTarget(gpu, front)
    let culledSide  = expect Prism.readTarget(gpu, side)
    expect renderer.resetView(views[0].view)
    let beforeReference = device.stats().drawnInstances
    expect renderer.renderViews(ref world, views)
    let withoutCull = device.stats().drawnInstances - beforeReference
    Swag.require(frontState.occludedDraws == 0 and withoutCull == withCull + 2 * HiddenInstances)
    let unculledFront = expect Prism.readTarget(gpu, front)
    let unculledSide  = expect Prism.readTarget(gpu, side)
    requireOcclusionFrame(ref culledFront, ref unculledFront)
    requireOcclusionFrame(ref culledSide, ref unculledSide)
    expect renderer.renderViews(ref world, views)

    // Both eyes translate and turn while the ballast still prevents the large texture
    // allocation. The camera looking at the wall continues to suppress its hidden cell.
    let frontEpoch = frontState.occlusion.epoch
    let sideEpoch  = sideState.occlusion.epoch
    for step in 8
    {
        views[0].camera.target.x += 0.02
        views[1].camera.target.y += 0.03
        views[0].camera.yaw      = Angle.fromDegrees(cast(f32, step + 1) * 0.4)
        views[1].camera.yaw      = Angle.fromDegrees(cast(f32, step + 1) * -0.5)
        discard expect Prism.readTarget(gpu, side)
        expect renderer.renderViews(ref world, views)
        Swag.require(frontState.occlusion.usable and frontState.occlusion.hidden == HiddenInstances)
        Swag.require(sideState.occlusion.usable and sideState.occlusion.hidden == 0)
        Swag.require(frontState.occludedDraws == HiddenInstances and sideState.occludedDraws == 0)
        Swag.require(frontState.occlusion.snapshot.camera.position().x != views[0].camera.position().x and
                     sideState.occlusion.snapshot.camera.position().y != views[1].camera.position().y)
        Swag.require(frontState.occlusion.epoch == frontEpoch and sideState.occlusion.epoch == sideEpoch)
        Swag.require(not hasImageDemand(images, 0) and device.stats().peakAllocatedBytes <= Budget)
    }

    renderer.setMeshPriority(second.firstMesh, 1)
    waitForStreamLoader(ref meshes.loader)

    // The mesh is read: its upload ranks ahead of the textures still waiting for memory. The
    // ranking is that of the step that admits it, so it is read at the frame that does.
    var rankedFirst = false
    let ranks       = func|renderer = ref renderer, world = ref world, views = ref views, ref rankedFirst|()->bool
    {
        expect renderer.renderViews(world, deref views)
        let mesh = ref renderer.meshStreaming!.meshes[1]
        if renderer.streamUploads.count >= 2 and
           not renderer.streamUploads[0].image and
           (mesh.uploadSequence or mesh.whole)
        {
            rankedFirst = true
        }

        return mesh.whole
    }

    Threading.waitUntil("the mesh of the second cell is whole", ranks)
    Swag.require(rankedFirst)

    expect gpu.writeBuffer(filler, 0, [1_u8, 2, 3, 4])
    gpu.destroyBuffer(filler)
    Swag.require(device.stats().retiringBytes >= fillerSize)
    renderer.setImagePriority(1, 1)

    // The second view rounds the wall. The first camera keeps moving without losing its result.
    let returnCamera = views[1].camera
    views[1].camera.target   = {}
    views[1].camera.yaw      = Angle.fromDegrees(75)
    views[0].camera.target.x += 0.02
    expect renderer.renderViews(ref world, views)
    Swag.require(frontState.occludedDraws == HiddenInstances and
                 not sideState.occlusion.usable and
                 sideState.occludedDraws == 0)
    Swag.require(hasImageDemand(images, 0))
    Swag.require(sideState.occlusion.epoch == sideEpoch + 1 and frontState.occlusion.epoch == frontEpoch)

    // Returning before polling the departure frame must not resurrect the old capture.
    views[1].camera = returnCamera
    views[0].camera.target.x += 0.02
    expect renderer.renderViews(ref world, views)
    Swag.require(not sideState.occlusion.usable and sideState.occlusion.epoch == sideEpoch + 2)
    Swag.require(frontState.occlusion.usable and frontState.occludedDraws == HiddenInstances)

    let ready = func|renderer = ref renderer, world = ref world, views = ref views, cells = ref cells, frontState|()->bool
    {
        expect renderer.renderViews(world, deref views)
        return cells.isReady(0) and frontState.occludedDraws == HiddenInstances
    }

    Threading.waitUntil("the first cell is ready behind the wall", ready)
    let covered = expect Prism.readTarget(gpu, front)

    // Animated placements can move without invalidating the pending GPU depth. The old
    // hint still marks the house as hidden, so the current-frame proof must restore it.
    let revision  = world.depthRevision
    let wall      = NodeItem.of(world.instanceOf(0))
    let scaleWall = Matrix4x4.createScale({-2, 2, 1})
    world.placeItem(wall, scaleWall, Matrix4x4.createTranslation({1.9, 0, 1.75}))
    world.notePlacementChange()
    Swag.require(world.depthRevision == revision)
    let beforePartial = device.stats().drawnInstances
    expect renderer.renderViews(ref world, views)
    let partialDraws  = device.stats().drawnInstances - beforePartial
    let hiddenPartial = frontState.occludedDraws
    Swag.require(frontState.occlusion.usable and
                 frontState.occlusion.hidden == HiddenInstances and
                 hiddenPartial > 0 and
                 hiddenPartial < HiddenInstances)
    let partlyRevealed = expect Prism.readTarget(gpu, front)
    expect renderer.resetView(views[0].view)
    let beforePartialReference = device.stats().drawnInstances
    expect renderer.renderViews(ref world, views)
    let partialReference = expect Prism.readTarget(gpu, front)
    Swag.require(device.stats().drawnInstances - beforePartialReference == partialDraws + 2 * hiddenPartial)
    requireOcclusionFrame(ref partlyRevealed, ref partialReference)
    Swag.require(partlyRevealed.pixels.toSlice() != covered.pixels.toSlice())

    // Return the wall before moving it completely out of the picture with another stale snapshot.
    world.placeItem(wall, scaleWall, Matrix4x4.createTranslation({0, 0, 1.75}))
    world.notePlacementChange()
    let reculls = func|renderer = ref renderer, world = ref world, views = ref views, device, front, frontState|()->bool
    {
        expect renderer.renderViews(world, deref views)
        let gpu: Prism.IDevice = device
        discard expect Prism.readTarget(gpu, front)
        return frontState.occludedDraws == HiddenInstances
    }

    Threading.waitUntil("the returned wall occludes again", reculls)
    world.placeItem(wall, Matrix4x4.createIdentity(), Matrix4x4.createTranslation({1200, 0, 0}))

    // Two quads now occupy the wall's old location. Alpha coverage and blending
    // both leave the previously hidden geometry visible through their footprint.
    world.placeItem(NodeItem.of(world.instanceOf(1)), scaleWall, Matrix4x4.createTranslation({0, 0, 1.75}))
    world.placeItem(NodeItem.of(world.instanceOf(2)), scaleWall, Matrix4x4.createTranslation({0, 0, 1.5}))
    world.notePlacementChange()
    Swag.require(world.depthRevision == revision)
    expect renderer.renderViews(ref world, views)
    Swag.require(frontState.occlusion.usable and
                 frontState.occlusion.hidden == HiddenInstances and
                 frontState.occludedDraws == 0)
    let revealed = expect Prism.readTarget(gpu, front)
    expect renderer.resetView(views[0].view)
    expect renderer.renderViews(ref world, views)
    let reference = expect Prism.readTarget(gpu, front)
    requireOcclusionFrame(ref revealed, ref reference)
    Swag.require(revealed.pixelColor(32, 32).r < covered.pixelColor(32, 32).r)

    let third = expect cells.mountPack(ref coast)
    Swag.require(cells.remove(0))
    expect cells.prefetch(2, [StreamCellPlacement{third.firstMesh, Matrix4x4.createTranslation({3200, 0, 0})}])
    cells.setVisible(2, true)
    views[0].camera.target.x = 3200
    views[1].camera = camera
    views[1].camera.target.x = 1600
    expect renderer.renderViews(ref world, views)
    Swag.require(not frontState.occlusion.usable and
                 not sideState.occlusion.usable and
                 frontState.occludedDraws == 0 and
                 sideState.occludedDraws == 0)
    let packed = func|renderer = ref renderer, world = ref world, views = ref views, cells = ref cells|()->bool
    {
        expect renderer.renderViews(world, deref views)
        return cells.isReady(1) and cells.isReady(2)
    }

    Threading.waitUntil("the packs of both cells are ready", packed)
    let pixels = expect Prism.readTarget(gpu, front)
    Swag.require(pixels.pixelColor(32, 32).r > 200)
    let stats = device.stats()
    Swag.require(stats.peakAllocatedBytes <= Budget and stats.budgetDenials > startDenials)
    Console.printf("partial coverage: % of % hidden draws, % Vulkan draws versus % without culling\n",
                   hiddenPartial,
                   HiddenInstances,
                   partialDraws,
                   partialDraws + 2 * hiddenPartial)
    Console.printf("two views: % byte peak, % denied commitments, % draws with occlusion versus % without\n",
                   stats.peakAllocatedBytes,
                   stats.budgetDenials,
                   withCull,
                   withoutCull)
}

// Teleports between packs mounted while the renderer is live. A temporary allocation
// prevents the first texture from fitting, and cannot be replaced until its retirement.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const MiB    = 1024 * 1024_u64
    const Budget = 64 * MiB
    var files: DocumentFiles = documentFiles()
    let first  = expect WorldPack.open(writeWorldPack(ref files, "gate.swagpack", 1536, 40).toString())
    let second = expect WorldPack.open(writeWorldPack(ref files, "tower.swagpack", 1536, 100).toString())
    let third  = expect WorldPack.open(writeWorldPack(ref files, "shore.swagpack", 1536, 220).toString())

    let device = openTestDevice({validation: true, shaderFallbacks: false, memoryBudget: Budget, renderMemoryReserve: 4 * MiB})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.solarSky.enabled = false
    renderer.settings.toneMapper       = .Clamp
    let scene: Scene = {}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    expect renderer.render(ref world, camera, target, {})
    discard expect Prism.readTarget(gpu, target)

    // A replacement image fits. Its upload staging cannot coexist with the filler.
    let fillerSize = Budget - device.stats().allocatedBytes - 14 * MiB
    Swag.require(fillerSize > 8 * MiB)
    let fillerDesc     = BufferDesc{size: fillerSize, usage: .Storage}
    let filler         = expect gpu.createBuffer(fillerDesc, [])
    let initialDenials = device.stats().budgetDenials

    let packs: [3] *const WorldPack = [ref first, ref second, ref third]
    for pack, step in packs
    {
        let mount = expect cells.mountPack(pack)
        if not step
        {
            // The color payload exceeds this shared window. Its read and the mesh
            // still have to complete while the filler blocks its GPU upload.
            (unwrap renderer.streamScheduler).stagingBudget.limit = 2 * MiB
        }

        Swag.require(mount.firstMesh == step and mount.meshCount == 1)
        if step
        {
            Swag.require(cells.remove(step - 1))
        }

        let x = cast(f32, step) * 1600
        camera.target = {x, 0, 0}
        let placements: [1] StreamCellPlacement = [{mount.firstMesh, Matrix4x4.createTranslation({x, 0, 0})}]
        expect cells.prefetch(step, placements)
        cells.setVisible(step, true)

        if not step
        {
            let denied = func|renderer = ref renderer, world = ref world, camera = ref camera, target, device, initialDenials|()->bool
            {
                expect renderer.render(world, deref camera, target, {})
                return device.stats().budgetDenials > initialDenials and renderer.meshStreamingStats().resident == 1
            }

            Threading.waitUntil("the mesh base arrives while the filler denies the texture", denied)
            Swag.require(not cells.isReady(step))
            Swag.require(device.stats().peakAllocatedBytes <= Budget)
            expect gpu.writeBuffer(filler, 0, [1_u8, 2, 3, 4])
            gpu.destroyBuffer(filler)
            Swag.require(device.stats().retiringBytes >= fillerSize)
            var failure: Swag.Error
            let rejected = catch gpu.createBuffer(fillerDesc, []) into failure orelse BufferHandle{}
            defer gpu.destroyBuffer(rejected)
            Swag.require(failure.value() is GpuMemoryBudgetError)
        }

        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1 and renderer.meshStreamingStats().resident == 1)
        Swag.require(cells.isReady(step) and world.instanceCount() == 1)
        Swag.require(renderer.meshStreamingStats().drawnTriangles == 2)
        Swag.require(device.stats().peakAllocatedBytes <= Budget)
    }

    let shore = expect Prism.readTarget(gpu, target)
    Swag.require(shore.pixelColor(16, 16).r >= 200)
    Swag.require(cells.remove(2))
    camera.target = {}
    let previous: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    expect cells.prefetch(3, previous)
    cells.setVisible(3, true)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1 and renderer.meshStreamingStats().resident == 1)
    let gate = expect Prism.readTarget(gpu, target)
    Swag.require(cells.isReady(3) and gate.pixelColor(16, 16).r <= 60)

    cells.clear()
    expect renderer.render(ref world, camera, target, {})
    discard expect Prism.readTarget(gpu, target)
    renderer.finishFrames()
    let reclaimed = func|renderer = ref renderer, device|()->bool
    {
        return not (expect renderer.serviceStreaming()) and device.stats().retiringBytes == 0
    }
    Threading.waitUntil("the removed world's allocations retire", reclaimed)
    let stats = device.stats()
    Swag.require(stats.peakAllocatedBytes <= Budget)
    var commands: Commands.Catalog
    expect cells.registerCommands(ref commands, "world", "Test World")
    expect commands.run("world", WorldStreaming.MemoryStats.name, [], func|peak = stats.peakAllocatedBytes, denials = stats.budgetDenials|(value) fail
    {
        Swag.require(value is VulkanDeviceStats)
        if value is VulkanDeviceStats as report
        {
            Swag.require(report.peakAllocatedBytes == peak and report.budgetDenials == denials)
        }
    })
    Swag.require(renderer.imageStreamingStats().resident == 0 and renderer.meshStreamingStats().residentBytes == 0)
    let meshStaging  = (unwrap renderer.meshStreaming).loader.stats().stagingCapacity
    let imageStaging = (unwrap renderer.imageStreaming).loader.stats().stagingCapacity
    Console.printf("unmounted world staging: % mesh bytes, % image bytes\n", meshStaging, imageStaging)
    Swag.require(meshStaging == 0 and imageStaging == 0, "inactive streamers kept their staging arenas")
    Console.printf("world packs: % byte budget, % byte peak, % denied commitments\n", Budget, stats.peakAllocatedBytes, stats.budgetDenials)
}

// Reuses a cell ID during fast camera moves, then settles one cell and removes it while submitted
// Vulkan frames may still name its resources.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 2)
    let image = writeLevelsFile()
    defer catch File.delete(image.toString())
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.roots.clear()
    addImageFile(ref scene, image)
    scene.textures.add(Texture{image: 0})
    var material: Material
    material.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(material)
    scene.meshes[0].primitives[0].material = 0
    scene.meshes[1].primitives[0].material = 0

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.settings.solarSky.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    let origin = Matrix4x4.createIdentity()
    for index in 8
    {
        let placement: [1] StreamCellPlacement = [{cast(u32, index % 2), origin}]
        expect cells.prefetch(42, placement)
        cells.setVisible(42, true)
        expect renderer.render(ref world, camera, target, {})
        Swag.require(cells.remove(42) and world.instanceCount() == 0)
    }

    let last: [1] StreamCellPlacement = [{1, origin}]
    expect cells.prefetch(42, last)
    cells.setVisible(42, true)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1 and renderer.meshStreamingStats().resident == 1)
    Swag.require(cells.isReady(42) and renderer.meshStreamingStats().drawnTriangles > 0)
    Swag.require(cells.remove(42))
    Swag.require(device.stats().retiringBytes > 0 and device.stats().retiringBytes <= device.stats().usedBytes)

    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.meshStreamingStats().residentBytes == 0 and renderer.imageStreamingStats().resident == 0)
    discard expect Prism.readTarget(gpu, target)

    // A withdrawn replacement may still be recording on the transfer worker. Its
    // allocation must retire once the frame loop has submitted and collected its ticket.
    let retired = func|renderer = ref renderer, world = ref world, camera = ref camera, target, device|()->bool
    {
        if not device.stats().retiringBytes
        {
            return true
        }

        expect renderer.render(world, deref camera, target, {})
        let gpu: Prism.IDevice = device
        discard expect Prism.readTarget(gpu, target)
        return false
    }

    Threading.waitUntil("the withdrawn replacement retires", retired)
}

// Moving the terrain and scatter grids while a frame is in flight updates both sets of draws.
// Returning to the original cell must restore exactly the same pixels.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    scene.materials[0].setTexture(.BaseColor, {})
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.solarSky.enabled = false
    renderer.settings.toneMapper       = .Clamp
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    let home = WorldCell{134_217_726, -134_217_728}
    let scatterHome = WorldCell{home.x * 16, Swag.S32.Min}
    var terrain = expect TerrainStreaming.create(ref renderer, ref world, home, 128, 1)
    var scatter = expect WorldStreaming.create(ref renderer, ref world)
    let grids: [1] TerrainOriginGrid = [{ref scatter, 8}]
    expect terrain.setGridOrigin(home, grids)
    let half = Matrix4x4.createScale({0.5, 0.5, 0.5})
    let land: [1] StreamCellPlacement = [{0, half.multiplied(Matrix4x4.createTranslation({-0.4, 0, 0}))}]
    let detail: [1] StreamCellPlacement = [{0, half.multiplied(Matrix4x4.createTranslation({0.4, 0, 0}))}]
    expect terrain.cells.prefetchCell(home, land)
    expect scatter.prefetchCell(scatterHome, detail)
    Swag.require(terrain.cells.setVisible(home.id(), true) and scatter.setVisible(scatterHome.id(), true))
    expect renderer.render(ref world, camera, target, {})
    let reference = expect Prism.readTarget(gpu, target)
    expect renderer.render(ref world, camera, target, {})
    expect terrain.setGridOrigin({home.x + 1, home.z}, grids)
    expect renderer.render(ref world, camera, target, {})
    let away = expect Prism.readTarget(gpu, target)
    Swag.require(away.pixels.toSlice() != reference.pixels.toSlice())
    expect terrain.setGridOrigin(home, grids)
    expect renderer.render(ref world, camera, target, {})
    let restored = expect Prism.readTarget(gpu, target)
    Swag.require(restored.pixels.toSlice() == reference.pixels.toSlice())
}

// A red proxy covers both blue half-squares until the complete replacement is available.
// Every covered pixel must survive switching in either direction.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var scene = texturedSquares(2, {})
    scene.roots.clear()
    for ref material in scene.materials
    {
        material.setTexture(.BaseColor, {})
    }

    scene.materials[0].baseColor = {1, 0, 0, 1}
    scene.materials[1].baseColor = {0, 0, 1, 1}
    let half = Matrix4x4.createScale({0.5, 1, 1})
    let coarse:  [1] StreamCellPlacement = [{2, Matrix4x4.createIdentity()}]
    let left:    [1] StreamCellPlacement = [{1, half.multiplied(Matrix4x4.createTranslation({-0.5, 0, 0}))}]
    let right:   [1] StreamCellPlacement = [{1, half.multiplied(Matrix4x4.createTranslation({0.5, 0, 0}))}]
    let sources: [2] StreamCellPlacement = [left[0], right[0]]
    var leaves:  [2] HlodCell
    leaves[1].origin = {2, 0}
    for ref leaf in leaves
    {
        leaf.placements.add(sources)
    }

    let blocks = expect scene.buildHlodLevel(leaves, 1, ratio: 1)
    Swag.require(blocks.count == 2 and scene.meshes.count == 3)
    scene.meshes[2].primitives[0].material = 0
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.gpuCulling       = true
    renderer.settings.gpuOcclusion     = false
    renderer.settings.solarSky.enabled = false
    renderer.settings.toneMapper       = .Clamp
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))

    let children: [2] u64 = [1, 2]
    expect cells.prefetch(0, coarse)
    Swag.require(cells.trySetDetail(0, children, false))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let reference = expect Prism.readTarget(gpu, target)
    expect cells.prefetch(1, left)
    Swag.require(not cells.trySetDetail(0, children, true))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let pending = expect Prism.readTarget(gpu, target)
    Swag.require(pending.pixels.toSlice() == reference.pixels.toSlice())

    expect cells.prefetch(2, right)
    var previous = 0
    for step in 5
    {
        let forward = step != 2
        Swag.require(not cells.advanceDetail(0, children, forward, 0.0625))
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let frame = expect Prism.readTarget(gpu, target)
        var blue  = 0
        var red   = 0
        for y in 64
        {
            for x in 64
            {
                let before = reference.pixelColor(cast(s32, x), cast(s32, y))
                if before.r > before.b
                {
                    let pixel = frame.pixelColor(cast(s32, x), cast(s32, y))
                    Swag.require(pixel.r != pixel.b)
                    if pixel.b > pixel.r
                    {
                        blue += 1
                    }
                    else
                    {
                        red += 1
                    }
                }
            }
        }

        Swag.require(red > 0 and blue > 0)
        Swag.require(forward ? blue > previous : blue < previous)
        previous = blue
    }

    Swag.require(cells.advanceDetail(0, children, true, 0.0625))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let detail  = expect Prism.readTarget(gpu, target)
    var covered = 0
    for y in 64
    {
        for x in 64
        {
            let before = reference.pixelColor(cast(s32, x), cast(s32, y))
            let after  = detail.pixelColor(cast(s32, x), cast(s32, y))
            if before.r > before.b
            {
                Swag.require(after.b > after.r)
                covered += 1
            }
        }
    }

    Swag.require(covered > 256)
    Swag.require(cells.trySetDetail(0, children, false))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let restored = expect Prism.readTarget(gpu, target)
    Swag.require(restored.pixels.toSlice() == reference.pixels.toSlice())

    // The neighbor uses the same proxy mesh. Its GPU draw must stay fully
    // covered while the first instance moves to the per-draw fade path.
    expect cells.setGridOrigin({}, 1)
    expect cells.prefetchHlod(3, ref blocks[1])
    cells.setVisible(0, false)
    cells.setVisible(3, true)
    var bounds = squareBounds(0)
    bounds.add({3, 1, 0})
    camera.fit(bounds)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let neighbor = expect Prism.readTarget(gpu, target)
    cells.setVisible(0, true)
    Swag.require(not cells.advanceDetail(0, children, true, 0.125))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let mixed = expect Prism.readTarget(gpu, target)
    var stable, transitioning: u32
    for y in 64
    {
        for x in 64
        {
            let before = neighbor.pixelColor(cast(s32, x), cast(s32, y))
            let after  = mixed.pixelColor(cast(s32, x), cast(s32, y))
            if before.r > before.b
            {
                Swag.require(after.r > after.b)
                stable += 1
            }
            else if after.b > after.r
            {
                transitioning += 1
            }
        }
    }

    Swag.require(stable > 64 and transitioning > 32)
}

// A disk proxy replaces a resident square, survives eviction and returns with
// identical coverage. The detailed square remains visible during the first read.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "square.hlod")
    files.names.add("square.hlod")
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    scene.materials[0].setTexture(.BaseColor, {})
    scene.materials[0].baseColor = {1, 0, 0, 1}
    var leaves: [2] HlodCell
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    leaves[1].origin.x = 2
    leaves[1].placements.add(StreamCellPlacement{0, Matrix4x4.createTranslation({0, 1, 0})})
    var catalog = texturedSquares(1, {})
    let cache   = cookDirectory()
    defer catch Directory.delete(cache, true)
    let options = CookOptions{directory: cache}
    var stats: Prism.Cook.CacheStats
    discard expect catalog.buildHlodLevel(leaves, 128, ratio: 1, cook: options)
    discard expect catalog.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: options, cookStats: ref stats)
    Swag.require(stats.localHits == 2 and not stats.misses)
    expect Directory.delete(cache, true)
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target       = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.solarSky.enabled = false
    renderer.settings.toneMapper       = .Clamp
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.setGridOrigin({}, 128)
    expect cells.prefetchHlod(1, ref leaves[0])
    cells.setVisible(1, true)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let reference = expect Prism.readTarget(gpu, target)
    Swag.require(reference.pixelColor(32, 32).r > reference.pixelColor(32, 32).b)
    let baseBytes = renderer.meshStreamingStats().residentBytes
    var region    = expect HlodRegion.open(path.toString(), 128)
    let budget    = HlodMountBudget{1, 1, 0}
    let pending   = expect cells.mountHlodStep(ref region, budget)
    Swag.require(pending.isEmpty() and region.remainingMeshes() == 1)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let midway = expect Prism.readTarget(gpu, target)
    Swag.require(midway.pixels.toSlice() == reference.pixels.toSlice())
    let resolving = expect cells.mountHlodStep(ref region, budget)
    Swag.require(resolving.isEmpty() and region.remainingNodes() == 1)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let blocks = expect cells.mountHlodStep(ref region, budget)
    Swag.require(blocks.count == 2)
    Swag.require(renderer.meshStreamingStats().active == 0 and world.instanceCount() == 1)
    for _ in 2
    {
        expect cells.prefetchHlod(0, ref blocks[0])
        Swag.require(not cells.advanceDetail(0, [1], false, 0.125))
        Swag.require(world.instanceCount() == 1)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
        Swag.require(not cells.advanceDetail(0, [1], false, 0.125))
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let fading = expect Prism.readTarget(gpu, target)
        Swag.require(fading.pixels.toSlice() == reference.pixels.toSlice())
        Swag.require(cells.advanceDetail(0, [1], false, 0.125))
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let coarse = expect Prism.readTarget(gpu, target)
        Swag.require(coarse.pixels.toSlice() == reference.pixels.toSlice())
        Swag.require(cells.trySetDetail(0, [1], true))
        cells.remove(0)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().active == 0, expectedMeshBytes: ref baseBytes, waitForLoader: false)
    }
}

// A hidden replacement can publish its first drawable data even when every upload window
// has expired. The proxy continues to cover the view until the replacement is ready.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var files = documentFiles()
    let packed = expect WorldPack.open(writeWorldPack(ref files, "hidden.swagpack", 128, 40).toString())
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    var scene = texturedSquares(1, {})
    scene.materials[0].setTexture(.BaseColor, {})
    scene.nodes.clear()
    scene.roots.clear()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.prefetch(0, [StreamCellPlacement{0, Matrix4x4.createIdentity()}])
    Swag.require(cells.setVisible(0, true))
    let proxy = (unwrap cells.cells.tryFind(0)).value.instances[0]
    let mounted = expect cells.mountPack(ref packed)
    expect cells.prefetch(1, [StreamCellPlacement{mounted.firstMesh, Matrix4x4.createIdentity()}])
    Swag.require(world.instanceCount() == 1 and not cells.isReady(1))

    let geometry = unwrap renderer.meshStreaming
    var deadline = StreamingFrameBudget.start(true, 33)
    Threading.Thread.sleep(5_ms)
    Swag.require(not deadline.hasRoom())
    Threading.waitUntil("the hidden geometry is prepared without publishing it", func|renderer = ref renderer, geometry, ref deadline|()->bool
    {
        expect renderer.admitStreaming(renderer.imageStreaming, geometry, capped: true, viewDemandOnly: true, budget: deadline)
        return not geometry.ready.isEmpty()
    })
    Swag.require(not cells.advanceDetail(0, [1], true, 0.125))
    Swag.require(world.instanceCount() == 1 and not cells.isReady(1))

    Swag.require(cells.setHandoffPriority(1, true))
    var passes = 0_u32
    Threading.waitUntil("the hidden replacement becomes drawable with an expired budget", func|renderer = ref renderer, geometry, ref deadline, cells = ref cells, world = ref world, proxy, ref passes|()->bool
    {
        expect renderer.admitStreaming(renderer.imageStreaming, geometry, capped: true, viewDemandOnly: true, budget: deadline)
        passes += 1
        Swag.require(world.instanceCount() == 1 and world.contains(proxy))
        return cells.isReady(1)
    })
    Console.printf("hidden handoff: ready in % expired pass(es), % live proxy instance\n", passes, world.instanceCount())
    Swag.require(not cells.advanceDetail(0, [1], true, 0.125) and world.instanceCount() == 2 and world.contains(proxy))
    Swag.require(cells.advanceDetail(0, [1], true, 0.125) and world.instanceCount() == 1 and not world.contains(proxy))
}
