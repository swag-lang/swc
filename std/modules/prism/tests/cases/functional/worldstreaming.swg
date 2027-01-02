#global private

using Core, Core.Math

struct CatalogReadSource
{
    memory: Streaming.MemorySource
    reads:  Array!{Streaming.Pack.Range}
}

impl Streaming.ISource for CatalogReadSource
{
    mtd impl decompresses(_: Streaming.Codec)->bool => false

    mtd impl submit(reads: [..] const (*Streaming.Read), completions: *Streaming.CompletionQueue)
    {
        for read in reads
        {
            .reads.add({read.offset, read.size})
        }

        let memory: Streaming.ISource = ref .memory
        memory.submit(reads, completions)
    }
}

// Shares work between cells, preserves their hidden state until publication, and
// discards stale or cancelled preparation without claiming any instance slots.
#test
{
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    var world: RenderWorld
    world.extract(ref scene)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)

    let coordinate = WorldCell{-12, 9}
    let grid = coordinate.id()
    let identity = Matrix4x4.createIdentity()
    let placements: [3] StreamCellPlacement = [
        {0, Matrix4x4.createScale({-2, 1, 3}).multiplied(Matrix4x4.createTranslation({1, 2, 3}))},
        {0, Matrix4x4.createScale({1, 0, 1})},
        {0, identity}]
    expect cells.setGridOrigin({-11, 8}, 24)
    expect cells.prefetchCell(coordinate, placements)
    let proxyPlacements: [1] StreamCellPlacement = [{0, identity}]
    expect cells.prefetch(1, proxyPlacements)
    expect cells.prefetch(2, placements)
    Swag.require(cells.setVisible(1, true))
    let unrelated = world.add(0, identity)
    var handoff: WorldHandoff
    var mirror: RenderWorld
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    let before = world.changeCursor()
    let slots = world.slotCount()
    var budget = WorldCellActivationBudget{2, Swag.U64.Max}
    Swag.require(not cells.prepareActivation(grid, ref budget) and budget.placements == 0)
    Swag.require(not cells.prepareActivation(2, ref budget))
    Swag.require(world.instanceCount() == 2 and world.slotCount() == slots)
    Swag.require(world.changeCursor().serial == before.serial and cells.isVisible(1) and not cells.isVisible(grid))
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 0 and mirror.instanceCount() == 2)

    budget = {1, 0}
    Swag.require(not cells.prepareActivation(grid, ref budget) and budget.placements == 1)
    budget = {1, Swag.U64.Max}
    Swag.require(cells.prepareActivation(grid, ref budget))
    expect cells.setGridOrigin({-14, 11}, 16)
    budget = {2, Swag.U64.Max}
    Swag.require(not cells.prepareActivation(grid, ref budget))

    expect world.setMeshWind(0, {0.25, 0.125})
    budget = {3, Swag.U64.Max}
    Swag.require(cells.prepareActivation(grid, ref budget) and budget.placements == 0)
    Swag.require(cells.trySetDetail(1, [grid], true) and world.instanceCount() == 4)
    Swag.require(not cells.isVisible(1) and cells.isVisible(grid))
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1 and mirror.instanceCount() == 4)
    let entry = ref (unwrap cells.cells.tryFind(grid)).value
    let offset = Vector3{32, 0, -32}
    for instance, index in entry.instances
    {
        let transform = placements[index].translated(offset)
        let equivalent = world.add(0, transform)
        Swag.require(mirror.contains(instance) and mirror.transform(instance) == transform)
        Swag.require(world.transform(instance) == transform)
        Swag.require(world.boxes[instance.slot].center == world.boxes[equivalent.slot].center)
        Swag.require(world.boxes[instance.slot].extent == world.boxes[equivalent.slot].extent)
        Swag.require(world.mirrored[instance.slot] == world.mirrored[equivalent.slot])
        Swag.require(world.singular[instance.slot] == world.singular[equivalent.slot])
        world.remove(equivalent)
    }

    let old = entry.instances[0]
    Swag.require(cells.trySetDetail(1, [grid], false) and not world.contains(old))
    budget = {2, Swag.U64.Max}
    Swag.require(not cells.prepareActivation(grid, ref budget))
    Swag.require(cells.setVisible(grid, false) and entry.prepared.capacity == 0)
    budget = {1, Swag.U64.Max}
    Swag.require(not cells.prepareActivation(grid, ref budget))
    Swag.require(cells.remove(grid) and world.instanceCount() == 2 and world.contains(unrelated) and cells.isVisible(1))
    Swag.require(not cells.prepareActivation(grid, ref budget))
}

// Tools can advance a budgeted transition and receive whether it completed. Invalid groups
// are rejected before either side changes visibility.
#test
{
    var scene = texturedSquares(1, {})
    scene.nodes.clear()
    scene.roots.clear()
    var world: RenderWorld
    world.extract(ref scene)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let placement = [StreamCellPlacement{0, Matrix4x4.createIdentity()}]
    expect cells.prefetch(1, placement)
    expect cells.prefetch(2, placement)
    Swag.require(cells.setVisible(1, true))
    var commands: Commands.Catalog
    expect cells.registerCommands(ref commands, "world", "Test World")
    var otherWorld: RenderWorld
    otherWorld.extract(ref scene)
    var otherRenderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect otherRenderer.upload(ref scene)
    var otherCells = expect WorldStreaming.create(ref otherRenderer, ref otherWorld)
    expect otherCells.prefetch(1, placement)
    expect otherCells.prefetch(2, placement)
    Swag.require(otherCells.setVisible(1, true))
    expect otherCells.registerCommands(ref commands, "other", "Other World")
    requireError(try commands.run("world", "prism.world.cell.detail.advance", ["proxy: 1", "children: 2", "children: 2", "detailed: true", "elapsedSeconds: 0"]))
    requireError(try commands.run("world", "prism.world.cell.detail.advance", ["proxy: 1", "children: 9", "detailed: true", "elapsedSeconds: 0"]))
    requireError(try commands.run("world", "prism.world.cell.detail.advance", ["proxy: 1", "children: 2", "detailed: true", "elapsedSeconds: -1"]))
    Swag.require(cells.isVisible(1) and not cells.isVisible(2))
    var progress: WorldCellDetailProgress
    expect commands.run("world", "prism.world.cell.detail.advance", ["proxy: 1", "children: 2", "detailed: true", "elapsedSeconds: 0", "durationSeconds: 0", "microseconds: 0"], func|ref progress|(value) fail
    {
        if value is WorldCellDetailProgress as result { progress = deref result }
    })
    Swag.require(progress.complete and not progress.proxyVisible and progress.visibleChildren == 1 and progress.totalChildren == 1 and progress.remainingMicroseconds == 0)
    Swag.require(not cells.isVisible(1) and cells.isVisible(2))
    Swag.require(otherCells.isVisible(1) and not otherCells.isVisible(2))
}

// Catalog metadata can fit in one pack chunk or cross a boundary. Each stored chunk
// is fetched once, and bulk JSON reads stay grouped without fetching the image.
#test
{
    var files = documentFiles()
    const Chunk = cast(u64, Streaming.Pack.ChunkSize)
    const Last:  [3] u32 = [0, 1, 3]
    const Calls: [3] u64 = [1, 2, 3]
    for minimum, scenario in [0_u64, Chunk - 24, 3 * Chunk]
    {
        let path  = writeWorldPack(ref files, "catalog.swagpack", 256, 20, minimumJsonBytes: minimum)
        let bytes = expect File.readAllBytes(path)
        let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
        let id    = index.find(WorldPack.Resource)
        let span  = index.resourceChunks(id)
        Swag.require(span.count > Last[scenario] + 1)

        var source: CatalogReadSource
        source.memory.add(path.toString(), bytes.toSlice())
        let scene = expect WorldPack.readCatalog(ref index, id, path.toString(), ref source, {})
        Swag.require(not scene.meshes[0].primitives[0].deferred.isEmpty())
        Swag.require(scene.imageFiles.count == 1 and scene.imageFiles[0].size > Chunk)
        Swag.require(source.reads.count == Calls[scenario])

        let limit = index.chunk(span.first + Last[scenario])
        for number in span.first to span.first + Last[scenario]
        {
            let chunk   = index.chunk(number)
            var covered = 0_u32
            for read in source.reads
            {
                let end = read.offset + read.size
                Swag.require(end <= limit.fileOffset + limit.storedSize)
                if read.offset <= chunk.fileOffset and end >= chunk.fileOffset + chunk.storedSize
                {
                    covered += 1
                }
            }

            Swag.require(covered == 1)
        }
    }
}

// Mounts one pack while another may still be loading. Existing scene instances and catalog
// indices survive while both packs deliver geometry and images from their own file ranges.
#test
{
    var files = documentFiles()
    let first = expect WorldPack.open(writeWorldPack(ref files, "first.swagpack", 4, 30).toString())
    let other = writeWorldPack(ref files, "second.swagpack", 8, 220)
    let scene = texturedSquares(1, {})
    var world: RenderWorld
    world.extract(ref scene)
    let original        = world.instanceOf(0)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.emissiveLights = true
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)

    let firstMount = expect cells.mountPack(ref first)
    Swag.require(firstMount.firstMesh == 1 and firstMount.meshCount == 1)
    let origin = Matrix4x4.createIdentity()
    let firstCell: [1] StreamCellPlacement = [{firstMount.firstMesh, origin}]
    expect cells.prefetch(1, firstCell)
    expect cells.prefetch(19, firstCell)
    var commands: Commands.Catalog
    expect cells.registerCommands(ref commands, "world", "Test World")
    Swag.require(commands.entries("world").count == 10)

    let meshIndex  = renderer.streamedPrimitivesOf(firstMount.firstMesh)[0]
    let imageIndex = (unwrap cells.cells.tryFind(1)).value.images[0].index
    let mesh       = ref (unwrap renderer.meshStreaming).meshes[meshIndex]
    let image      = ref (unwrap renderer.imageStreaming).images[imageIndex]
    expect commands.run("world", WorldStreaming.HandoffPriority.name, ["cell: 1", "enabled: true"])
    Swag.require(cells.setHandoffPriority(19, true) and cells.setHandoffPriority(19, true))
    Swag.require(mesh.handoffRefs == 2 and image.handoffRefs == 2)
    cells.setVisible(1, true)
    Swag.require(mesh.handoffRefs == 1 and image.handoffRefs == 1)
    Swag.require(cells.remove(19) and not cells.setHandoffPriority(19, true))
    Swag.require(not mesh.handoffRefs and not image.handoffRefs)

    expect commands.run("world", "prism.world.wind.set", ["x: 4", "z: 2"])
    Swag.require(world.wind().velocity == Vector3{4, 0, 2})
    requireError(try commands.run("world", "prism.world.wind.set", ["gustPeriod: 0"]))
    Swag.require(world.wind().velocity == Vector3{4, 0, 2})
    var sampled: Vector3
    expect commands.run("world", "prism.world.wind.sample", ["x: 1200000000", "seconds: 1"], func|ref sampled|(value) fail
    {
        if value is Vector3 as result
        {
            sampled = deref result
        }
    })
    Swag.require(sampled == Vector3{4, 0, 2})
    expect commands.run("world", "prism.world.wind.mesh.set", ["mesh: 1", "branchBend: 0.25", "leafFlutter: 0.05"])
    requireError(try commands.run("world", "prism.world.wind.mesh.set", ["mesh: 1", "branchBend: -1"]))
    var meshWind: MeshWind
    expect commands.run("world", "prism.world.wind.mesh.get", ["mesh: 1"], func|ref meshWind|(value) fail
    {
        if value is MeshWind as result
        {
            meshWind = deref result
        }
    })
    Swag.require(meshWind.branchBend == 0.25 and meshWind.leafFlutter == 0.05)
    requireError(try commands.run("world", WorldStreaming.MountPack.name, ["path: "]))
    requireError(try commands.run("world", WorldStreaming.ReserveHlod.name, ["meshes: 8", "primitives: 4"]))
    var accepted: HlodReservation
    expect commands.run("world", WorldStreaming.ReserveHlod.name, ["meshes: 8", "primitives: 16"], func|ref accepted|(value) fail
    {
        if value is HlodReservation as result
        {
            accepted = deref result
        }
    })
    Swag.require(accepted.meshes == 8 and accepted.primitives == 16)
    Swag.require(world.meshBoxes.count == 2 and world.meshBoxes.capacity >= 10)
    var secondMount: WorldPackMount
    let argument = Format.toString("path: %", other)
    expect commands.run("world", WorldStreaming.MountPack.name, [argument.toString()], func|ref secondMount|(value) fail
    {
        if value is WorldPackMount as result
        {
            secondMount = deref result
        }
    })
    Swag.require(secondMount.firstMesh == 2 and secondMount.meshCount == 1)
    let secondCell: [1] StreamCellPlacement = [{secondMount.firstMesh, origin}]
    expect cells.prefetch(2, secondCell)
    cells.setVisible(2, true)
    Swag.require(world.contains(original) and world.instanceCount() == 3)

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 2 and
                                                                                                            renderer.meshStreamingStats().resident == 2 and
                                                                                                            renderer.meshStreamingStats().proxies == 2)
    Swag.require(cells.isReady(1) and cells.isReady(2))
    let materials = ref renderer.rayScene
    let bytes     = device.contents[materials.materialArray.buffer.id - 1].toSlice()
    for mesh in [firstMount.firstMesh, secondMount.firstMesh]
    {
        let material = renderer.primitives[renderer.meshFirst[mesh]].material
        let traced   = ref materials.materials[material]
        let offset   = material * #sizeof(TracedMaterial)
        Swag.require(traced.textures[0] == renderer.materialTable[material].maps[0].x and traced.textures[0] != 0)
        Swag.require(Memory.compare(bytes.buffer + offset, traced, #sizeof(TracedMaterial)) == 0,
                     "the new material's streamed texture did not reach the traced buffer")
    }

    Swag.require(renderer.imageStreamingStats().resident == 4 * 4 * 4 + 8 * 8 * 4)
    Swag.require(renderer.meshStreamingStats().proxies == 2)
    cells.remove(1)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().resident == 8 * 8 * 4 and renderer.meshStreamingStats().proxies == 1)
    Swag.require(world.contains(original) and cells.isReady(2) and world.instanceCount() == 2)
}

// Prefetches two cells sharing a mesh and texture. Leaving one releases only its instances and
// unique geometry. Leaving both frees every level and tracing proxy, and the same catalog can
// then accept a cell again without growing its geometry slot arrays.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 2, 2)
    let image = writeLevelsFile()
    defer catch File.delete(image.toString())
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.roots.clear()
    addImageFile(ref scene, image)
    scene.textures.add(Texture{image: 0})
    var material: Material
    material.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(material)
    scene.meshes[0].primitives[0].material = 0
    scene.meshes[1].primitives[0].material = 0

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var world:  RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: cache, racyWindow: 0}})
    renderer.settings.emissiveLights = true
    expect renderer.upload(ref scene)
    let images = unwrap renderer.imageStreaming
    let meshes = unwrap renderer.meshStreaming
    Swag.require(images.loader.isIdle() and meshes.loader.isIdle())
    Swag.require(renderer.imageStreamingStats().images == 1 and renderer.imageStreamingStats().active == 0)
    Swag.require(renderer.meshStreamingStats().primitives == 2 and renderer.meshStreamingStats().active == 0)

    var cells                           = expect WorldStreaming.create(ref renderer, ref world)
    let origin                          = Matrix4x4.createIdentity()
    let first:  [2] StreamCellPlacement = [{0, origin}, {1, origin}]
    let second: [2] StreamCellPlacement = [{0, origin}, {0, origin}]
    Swag.require(not cells.contains(10))
    expect cells.prefetch(10, first)
    Swag.require(cells.contains(10))
    expect cells.prefetch(20, second)
    requireError(try cells.prefetch(10, []))
    Swag.require(world.instanceCount() == 0 and not cells.isReady(10))

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    Threading.waitUntil("the world cells finish streaming", func|renderer = ref renderer, world = ref world, camera = ref camera, target, cells = ref cells|()->bool
    {
        expect renderer.render(world, deref camera, target, {})
        return cells.isReady(10) and cells.isReady(20)
    })
    Swag.require(renderer.imageStreamingStats().resident == 87_380)
    Swag.require(renderer.meshStreamingStats().cooked == 2)
    let slots = renderer.meshLevels.count
    Swag.require(cells.setVisible(10, true) and cells.setVisible(20, true))
    Swag.require(cells.setVisible(20, true) and world.instanceCount() == 4)

    Swag.require(cells.remove(10))
    Swag.require(not cells.contains(10) and cells.contains(20))
    Swag.require(world.instanceCount() == 2 and cells.isReady(20))
    Swag.require(renderer.meshStreamingStats().active == 1 and renderer.meshStreamingStats().resident == 1)
    Swag.require(renderer.imageStreamingStats().active == 1)
    Swag.require(cells.setVisible(20, false) and world.instanceCount() == 0 and cells.isReady(20))
    cells.clear()
    Swag.require(cells.cells.capacity == 0 and cells.fades.capacity == 0)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().proxies == 0 and renderer.imageStreamingStats().resident == 0)

    // Count each shared resource once even when both the first and later meshes recur.
    let repeated: [5] StreamCellPlacement = [{1, origin}, {0, origin}, {0, origin}, {1, origin}, {0, origin}]
    expect cells.prefetch(30, repeated)
    Swag.require(renderer.cellMeshRefs[0] == 1 and
                 renderer.cellMeshRefs[1] == 1 and
                 renderer.cellImageRefs[0] == 1)
    Swag.require(cells.setVisible(30, true) and world.instanceCount() == repeated.count)
    Swag.require(cells.remove(30) and not world.instanceCount())
    Swag.require(not renderer.cellMeshRefs[0] and not renderer.cellMeshRefs[1] and not renderer.cellImageRefs[0])

    expect cells.prefetch(10, second)
    Swag.require(cells.setVisible(10, true))
    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
    Swag.require(renderer.meshLevels.count == slots and world.instanceCount() == 2)
}

// Two absent images give each slot of a traced material its own neutral texture: white for the
// base color, black for the emission, although another material reads the same image as its base
// color. Cancelling one stream leaves its slot on the placeholder, including after the other
// arrives.
#test
{
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var scene = texturedSquares(2, {})
    addImageFile(ref scene, path)
    addImageFile(ref scene, path)
    scene.materials[0].setTexture(.Emissive, {texture: 1})
    scene.materials[0].alphaMode = .Blend
    scene.materials[1].alphaMode = .Mask
    scene.materials[0].setTexture(.Opacity, {texture: 1})
    scene.materials[1].setTexture(.Opacity, {texture: 1})
    scene.roots.clear()
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    renderer.settings.emissiveLights = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    let placeholder = renderer.imagePlaceholders[cast(u32, TexturePlaceholder.ColorWhite)].entry.index
    let dark        = renderer.imagePlaceholders[cast(u32, TexturePlaceholder.ColorBlack)].entry.index
    Swag.require(placeholder != dark and renderer.materials[0].maps[0].x == placeholder)
    Swag.require(renderer.materials[0].maps[cast(u32, TextureSlot.Emissive)].x == dark and renderer.materials[1].maps[0].x == placeholder)
    let opacity = cast(u32, TextureSlot.Opacity)
    let clear = renderer.imagePlaceholders[cast(u32, TexturePlaceholder.DataClear)].entry
    Swag.require(clear.isValid() and renderer.materials[0].maps[opacity].x == clear.index)
    Swag.require(renderer.materials[1].maps[opacity].x == renderer.imagePlaceholders[cast(u32, TexturePlaceholder.DataWhite)].entry.index)

    renderer.setImageStreamingActive(1, true)
    renderer.setImageStreamingActive(1, false)
    renderer.setImageStreamingActive(0, true)
    let streaming = unwrap renderer.imageStreaming
    waitForStreamLoader(ref streaming.loader)
    expect renderer.render(ref world, camera, target, {})
    waitForStreamLoader(ref streaming.loader)
    expect renderer.render(ref world, camera, target, {})
    let resident = renderer.rayScene.materials[0].textures
    Swag.require(resident[0] != placeholder and resident[3] == dark)
    Swag.require(renderer.imageStreamingStats().drawable == 1)

    renderer.setImageStreamingActive(0, false)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().resident == 0)
    let neutral = renderer.rayScene.materials[0].textures
    Swag.require(neutral[0] == placeholder and neutral[3] == dark)
}

// A view that culls on the CPU again measures its own draws alone: the coverage an earlier frame
// measured on the GPU is not added to them.
#test
{
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var scene = texturedSquares(1, {})
    addImageFile(ref scene, path)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.gpuCulling = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    camera.distance *= 3

    // Draws a frame and returns the coverage it measures for the image.
    let coverageOf = func|ref renderer, ref world, ref camera, target|()->f32
    {
        expect renderer.render(ref world, camera, target, {})
        let streaming = unwrap renderer.imageStreaming
        return streaming.planner ? streaming.planner.demand[0].coverage + streaming.planner.sample[0].coverage : streaming.images[0].coverage
    }

    discard coverageOf()
    let before  = coverageOf()
    let culling = ref renderer.viewState.gpuCulling
    culling.demand.clear()
    culling.demand.add({scale: 1, coverage: 0.25})
    culling.measured = true
    let after = coverageOf()
    Swag.require(before > 0 and before < 0.5, Format.toString("the square covers % of the view", before))
    Swag.require(Math.abs(after - before) < 0.001, "the view counts what the GPU measured before beside its own draws")
}

// A prediction spanning the origin visits each cell once, with the current square first.
#test
{
    var cells: Array!{WorldCell}
    let start  = WorldCell{-2, 1}
    let nearby = start.plan({8, -9}, ref cells, radius: 1, ahead: 3)
    Swag.require(nearby == 9 and cells.count == 24 and cells[0].id() == start.id())
    var ids: HashSet!{u64}
    for cell, index in cells
    {
        Swag.require(not ids.contains(cell.id()))
        discard ids.add(cell.id())
        let close = Math.abs(cell.x + 2) <= 1 and Math.abs(cell.z - 1) <= 1
        Swag.require(close == (index < nearby))
    }

    Swag.require(ids.contains(WorldCell{2, -3}.id()))
    Swag.require(not ids.contains(WorldCell{3, -4}.id()))
    Swag.require(WorldCell{-1, -1}.id() == Swag.U64.Max)
    Swag.require(WorldCell{-1, 0}.id() != WorldCell{0, -1}.id())

    // Reset the prediction after a teleport. Stale candidates must leave the output.
    let destination = WorldCell{Swag.S32.Max, Swag.S32.Min}
    Swag.require(destination.plan(destination, ref cells) == 4 and cells.count == 4)
    Swag.require(cells[0].id() == destination.id())
    Swag.require(destination.plan({Swag.S32.Min, Swag.S32.Max}, ref cells, radius: 0, ahead: 2) == 1)
    Swag.require(cells.count == 3 and cells[2].x == Swag.S32.Max - 2 and cells[2].z == Swag.S32.Min + 2)
}

// A shallow turn must keep the corridor connected in both directions.
#test
{
    var cells: Array!{WorldCell}
    let start = WorldCell{0, 0}
    Swag.require(start.plan({-4, 2}, ref cells, radius: 0) == 1)
    Swag.require(cells.count == 5 and cells[1].x == -1 and cells[1].z == 1)
    Swag.require(cells[3].x == -3 and cells[3].z == 2 and cells[4].x == -4)
    Swag.require(start.plan({0, 8}, ref cells, ahead: 0) == 9 and cells.count == 9)
    Swag.require(start.plan({0, 2}, ref cells) == 9 and cells.count == 15)
}

// Beyond float precision the same local transform survives repeated origin changes,
// hiding and showing a cell, and a slot reused by a non-streamed object.
#test
{
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let home  = WorldCell{2_000_000_000, -2_000_000_000}
    let next  = WorldCell{home.x + 1, home.z - 1}
    let local = Matrix4x4.createTranslation({0.125, 3, 0.25})
    let placements: [1] StreamCellPlacement = [{0, local}]
    expect cells.setGridOrigin(home, 128)
    expect cells.prefetchCell(next, placements)
    expect cells.prefetch(42, placements)
    Swag.require(cells.setVisible(next.id(), true) and cells.setVisible(42, true))
    let grid    = InstanceHandle{0, world.generations[0]}
    let fixed   = InstanceHandle{1, world.generations[1]}
    let shifted = Matrix4x4.createTranslation({128.125, 3, -127.75})
    requireMatrix(world.transform(grid), shifted, 0)

    requireError(try cells.setGridOrigin(next, 0))
    requireMatrix(world.transform(grid), shifted, 0)
    expect cells.setGridOrigin(next, 128)
    requireMatrix(world.transform(grid), local, 0)
    requireMatrix(world.transform(fixed), local, 0)
    let revision = world.depthRevision
    expect cells.setGridOrigin(next, 128)
    Swag.require(world.depthRevision == revision)

    // Reconstruct from the original placement after a distant excursion.
    expect cells.setGridOrigin({}, 128)
    expect cells.setGridOrigin(home, 128)
    requireMatrix(world.transform(grid), shifted, 0)
    requireMatrix(world.transform(fixed), local, 0)
    cells.setVisible(next.id(), false)
    expect cells.setGridOrigin(next, 128)
    cells.setVisible(next.id(), true)
    let shown = InstanceHandle{0, world.generations[0]}
    requireMatrix(world.transform(shown), local, 0)
    world.remove(shown)
    let replacement = world.add(0, local)
    expect cells.setGridOrigin(home, 128)
    cells.clear()
    Swag.require(world.instanceCount() == 1)
    requireMatrix(world.transform(replacement), local, 0)
}

// A reconstructed local placement and host camera project to the same point after a rebase.
#test
{
    var scene = screenCube()
    scene.roots.clear()
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var streaming = expect WorldStreaming.create(ref renderer, ref world)

    const CellWidth = 128_u32
    let west = cast(f64, Swag.S32.Min) * CellWidth
    let east = cast(f64, Swag.S32.Max) * CellWidth
    let positions: [9] [2] f64 = [
        [0, 0],
        [1_000, -1_000], [-1_000, 1_000],
        [100_000, -100_000], [-100_000, 100_000],
        [1_000_000, -1_000_000], [-1_000_000, 1_000_000],
        [west, east], [east, west]]
    let lens       = Camera{verticalFov: Angle.fromDegrees(90), nearPlane: 0.1, farPlane: 32}
    let projection = lens.projectionMatrix(16_f32 / 9)
    var maximumError: [2] [2] f64
    for position in positions
    {
        let home     = WorldCell{cast(s32, Math.floor(position[0] / CellWidth)), cast(s32, Math.floor(position[1] / CellWidth))}
        let adjacent = WorldCell{
            home.x == Swag.S32.Min ? home.x + 1 : home.x - 1,
            home.z == Swag.S32.Max ? home.z - 1 : home.z + 1}
        let localX    = position[0] - cast(f64, home.x) * CellWidth + 0.2175
        let localY    = 0.1167_f64
        let localZ    = position[1] - cast(f64, home.z) * CellWidth - 0.3713
        let local     = Vector3{cast(f32, localX), cast(f32, localY), cast(f32, localZ)}
        let placement = Matrix4x4.createTranslation(local)
        let id        = home.id()
        expect streaming.setGridOrigin(home, CellWidth)
        expect streaming.prefetchCell(home, [{mesh: 0, transform: placement}])
        Swag.require(streaming.setVisible(id, true))
        let cell     = ref (unwrap streaming.cells.tryFind(id)).value
        let instance = cell.instances[0]

        for _ in 1_000
        {
            for origin in [adjacent, home]
            {
                expect streaming.setGridOrigin(origin, CellWidth)
                Swag.require(world.contains(instance) and world.instanceCount() == 1)
                let point = world.transform(instance).transformPoint({})
                let dx    = cast(f64, cast(s64, home.x) - cast(s64, origin.x)) * CellWidth
                let dz    = cast(f64, cast(s64, home.z) - cast(s64, origin.z)) * CellWidth
                for depth, depthIndex in [1_f64, 10]
                {
                    let eye       = Vector3{cast(f32, dx + localX - 0.1843), cast(f32, localY + 0.1631), cast(f32, dz + localZ + depth)}
                    let view      = Matrix4x4.createTranslation(-eye)
                    let projected = view.multiplied(projection).transformPoint(point)
                    for height, sizeIndex in [1080_f64, 2160]
                    {
                        let halfHeight = height * 0.5
                        let halfWidth  = halfHeight * 16 / 9
                        let expectedX  = 0.1843 / depth * halfHeight
                        let expectedY  = -0.1631 / depth * halfHeight
                        let errorX     = Math.abs(cast(f64, projected.x) * halfWidth - expectedX)
                        let errorY     = Math.abs(cast(f64, projected.y) * halfHeight - expectedY)
                        let error      = Math.max(errorX, errorY)
                        Swag.require(error < 0.1)
                        maximumError[depthIndex][sizeIndex] = Math.max(maximumError[depthIndex][sizeIndex], error)
                    }
                }
            }
        }

        requireMatrix(world.transform(instance), placement, 0)
        Swag.require(streaming.remove(id))
    }

    Console.printf("Prism CPU origin projection max axis error in pixels: 1 m HD %, UHD %; 10 m HD %, UHD %\n",
                   maximumError[0][0],
                   maximumError[0][1],
                   maximumError[1][0],
                   maximumError[1][1])
}

// Compare view-relative projection after quantizing positions in different render origins.
#test
{
    const CellWidth = 128_u32
    let projection = Camera{verticalFov: Angle.fromDegrees(90), nearPlane: 0.1, farPlane: 32}.projectionMatrix(16_f32 / 9)
    let shared     = WorldCell{3906, 0}
    let cells: [2] WorldCell = [{}, {7812, 0}]
    var errorX, errorY:         [3] f64
    var collapsedX, collapsedY: [3] u32
    for cell, view in cells
    {
        // 7812 cells plus 64 meters puts the second eye 1000 km from the first.
        let localX  = view == 0 ? 0.2175_f64 : 64.2175_f64
        let localY  = 0.1631_f64
        let origins = [shared, cell, cell]
        for elevation in [0_f64, 1_000_000]
        {
            var previous: [3] Vector3
            for sample in 64
            {
                let deltaX   = 0.1843 + cast(f64, sample) * 0.002
                let deltaY   = 0.1167 + cast(f64, sample) * 0.002
                let expected = projection.transformPoint({cast(f32, deltaX), cast(f32, deltaY), -1})
                for origin, mode in origins
                {
                    let offsetX = cast(f32, cast(s64, cell.x) - cast(s64, origin.x)) * CellWidth
                    let offsetZ = cast(f32, cast(s64, cell.z) - cast(s64, origin.z)) * CellWidth

                    // The third mode also subtracts a host-provided vertical origin before rounding.
                    let baseY  = mode == 2 ? 0.0_f64 : elevation
                    let eye    = Vector3{offsetX + cast(f32, localX), cast(f32, baseY + localY), offsetZ + 0.125}
                    let point  = Vector3{offsetX + cast(f32, localX + deltaX), cast(f32, baseY + localY + deltaY), offsetZ - 0.875}
                    let actual = projection.transformPoint(point - eye)
                    errorX[mode] = Math.max(errorX[mode], Math.abs(cast(f64, actual.x) - cast(f64, expected.x)) * 1920)
                    errorY[mode] = Math.max(errorY[mode], Math.abs(cast(f64, actual.y) - cast(f64, expected.y)) * 1080)
                    if sample
                    {
                        collapsedX[mode] += actual.x == previous[mode].x ? 1 : 0
                        collapsedY[mode] += actual.y == previous[mode].y ? 1 : 0
                    }

                    previous[mode] = actual
                }
            }
        }
    }

    Swag.require(errorX[0] > 10 and collapsedX[0] != 0 and errorX[1] < 0.01 and collapsedX[1] == 0)
    Swag.require(errorY[0] == errorY[1] and collapsedY[0] == collapsedY[1])
    Swag.require(errorY[1] > 10 and collapsedY[1] != 0 and errorY[2] < 0.01 and collapsedY[2] == 0)
    Swag.require(errorX[2] < 0.01 and collapsedX[2] == 0)
    Console.printf("Prism CPU distant views at 1 m, UHD axis errors in pixels: shared XZ % %, local XZ % %, local XYZ % %\n",
                   errorX[0],
                   errorY[0],
                   errorX[1],
                   errorY[1],
                   errorX[2],
                   errorY[2])
    Console.printf("Prism CPU distant views collapsed pairs by axis: shared XZ % %, local XZ % %, local XYZ % %\n",
                   collapsedX[0],
                   collapsedY[0],
                   collapsedX[1],
                   collapsedY[1],
                   collapsedX[2],
                   collapsedY[2])
}

// A rebase journals changed slots in cell and placement order, even during a wrap.
func checkGridRebaseJournal(cellCount, placementsPerCell: u32)
{
    const Stationary = 1_u32
    const Removed = 17_u32
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let home = WorldCell{2_000_000_000, -2_000_000_000}
    let next = WorldCell{home.x + 1, home.z}
    expect cells.setGridOrigin(home, 128)

    var placements: Array!{StreamCellPlacement}
    placements.resize(placementsPerCell)
    for ref placement, index in placements
    {
        let scale = (index % 3 == 0 ? -1 : index % 3 == 1 ? 1 : 0)
        let x = index == Stationary ? 1e12_f32 : cast(f32, index % 73)
        let model = Matrix4x4.createScale({scale, 1, 1}).multiplied(Matrix4x4.createTranslation({x, 0, 0}))
        deref placement = {0, model}
    }

    for index in cellCount
    {
        let cell = WorldCell{home.x + cast(s32, index), home.z + cast(s32, index % 2)}
        expect cells.prefetchCell(cell, placements.toSlice())
        Swag.require(cells.setVisible(cell.id(), true))
    }

    let homeInstances = (unwrap cells.cells.tryFind(home.id())).value.instances.toSlice()
    let removed = homeInstances[Removed]
    world.remove(removed)
    let fixed = Matrix4x4.createTranslation({2, 3, 5})
    let replacement = world.add(0, fixed)
    Swag.require(replacement.slot == removed.slot and replacement.generation != removed.generation)

    // The first word has missing rows. The next full word crosses the end of the ring.
    let beforeWrap = world.changeRing.count - 65
    for _ in world.changeEnd until beforeWrap
    {
        world.logChange(replacement.slot)
    }

    let before = world.changeCursor()
    let depth = world.depthRevision
    expect cells.setGridOrigin(next, 128)
    Swag.require(world.depthRevision == depth + 1)
    requireMatrix(world.transform(replacement), fixed, 0)
    requireMatrix(world.transform(homeInstances[Stationary]), placements[Stationary].transform, 0)

    var journal: Array!{u32}
    let expectedChanges = cast(u64, cellCount) * (placementsPerCell - 1) - 1
    Swag.require(world.changedSlots(before, ref journal) and journal.count == expectedChanges)
    var change = 0_u64
    for ref key, cell in cells.cells
    {
        discard deref key
        let dx = cast(s64, cell.coordinate.x) - next.x
        let dz = cast(s64, cell.coordinate.z) - next.z
        let offset = Vector3{cast(f32, dx) * 128, 0, cast(f32, dz) * 128}
        let instances = cell.instances.toSlice()
        for instance, index in instances where index != Stationary and world.contains(instance)
        {
            Swag.require(journal[change] == instance.slot)
            change += 1
            let expected = world.prepareStreamPlacement(ref placements[index], offset)
            requireMatrix(world.transform(instance), placements[index].translated(offset), 0)
            Swag.require(world.boxes[instance.slot].center == expected.box.center and world.boxes[instance.slot].extent == expected.box.extent)
            Swag.require(world.mirrored[instance.slot] == expected.mirrored and world.singular[instance.slot] == expected.singular)
        }
    }

    Swag.require(change == journal.count)
}

// A dense grid can contain one large cell or several smaller cells. A reused slot and
// placements whose translations round to their earlier values stay put in either layout.
#test
{
    checkGridRebaseJournal(3, 73)
    checkGridRebaseJournal(1, 65_536)
    checkGridRebaseJournal(5, 13_111)
}

// An authored image is fixed scene storage after its asynchronous preparation. A cell
// must wait for publication, then remain ready even when the image no longer counts as
// streaming residency. A failed preparation must not make it ready.
#test
{
    var scene = texturedSquares(1, {})
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [255_u8, 255, 255, 255]))
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.prefetch(1, [{mesh: 0, transform: Matrix4x4.createIdentity()}])
    let images = unwrap renderer.imageStreaming
    let image = ref images.images[0]
    Swag.require(not cells.isReady(1) and not image.decodedReady)
    Threading.waitUntil("the authored image is published", func|renderer = ref renderer, image|()->bool
    {
        discard expect renderer.serviceStreaming()
        return image.decodedReady
    })
    Swag.require(image.stage == .Idle and not image.residentBytes and cells.isReady(1))
    // A failed authored preparation retires at Idle without publishing.
    image.decodedReady = false
    Swag.require(not cells.isReady(1) and not cells.isReady(1, .SecondaryTextureFallbacks))
    image.decodedReady = true
}

// A resident sibling cannot replace half a proxy while the other sibling loads.
// Verify the reverse transition too, including a missing and then reloaded proxy.
#test
{
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var scene = texturedSquares(2, {})
    scene.roots.clear()
    addImageFile(ref scene, path)
    scene.materials[1].setTexture(.BaseColor, {})
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let plain:    [1] StreamCellPlacement = [{1, Matrix4x4.createIdentity()}]
    let mapped:   [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    let children: [2] u64 = [11, 12]
    expect cells.prefetch(10, plain)
    expect cells.prefetch(11, plain)
    Swag.require(cells.trySetDetail(10, children, false))
    let proxy = InstanceHandle{0, world.generations[0]}
    Swag.require(not cells.trySetDetail(10, children, true))
    Swag.require(not cells.trySetDetail(10, [], true))
    Swag.require(not cells.trySetDetail(10, [11, 10], false))
    expect cells.prefetch(12, mapped)
    Swag.require(cells.isReady(11) and not cells.isReady(12))
    Swag.require(not cells.trySetDetail(10, children, true))
    Swag.require(world.contains(proxy) and world.instanceCount() == 1)

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1)
    Swag.require(cells.trySetDetail(10, children, true))
    Swag.require(not world.contains(proxy) and world.instanceCount() == 2 and world.slotCount() == 2)
    let revision = world.depthRevision
    Swag.require(cells.trySetDetail(10, children, true) and world.depthRevision == revision)
    Swag.require(cells.remove(10))
    Swag.require(not cells.trySetDetail(10, children, false) and world.depthRevision == revision)
    expect cells.prefetch(10, plain)
    Swag.require(cells.trySetDetail(10, children, false))
    Swag.require(world.instanceCount() == 1 and cells.isReady(12))
    Swag.require(cells.trySetDetail(10, children, true) and world.instanceCount() == 2)

    // A child that loses its texture during a fade keeps the proxy until it has it again.
    Swag.require(cells.trySetDetail(10, children, false) and world.instanceCount() == 1)
    Swag.require(not cells.advanceDetail(10, children, true, 0.125) and world.instanceCount() == 3)
    let image = ref (unwrap renderer.imageStreaming).images[0]
    let bytes = image.residentBytes
    image.residentBytes = 0
    Swag.require(not cells.trySetDetail(10, children, true) and world.instanceCount() == 3)
    Swag.require(not cells.advanceDetail(10, children, true, 0.125) and world.instanceCount() == 3)
    image.residentBytes = bytes
    Swag.require(cells.advanceDetail(10, children, true, 0.125) and world.instanceCount() == 2)
}

// An unavailable occlusion map can use its placeholder once loading has failed.
// A cell that also needs the same image for base color must keep its proxy.
#test
{
    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var scene = texturedSquares(3, {})
    scene.roots.clear()
    addImageFile(ref scene, path)
    scene.materials[0].setTexture(.BaseColor, {})
    scene.materials[1].unlit = false
    scene.materials[1].setTexture(.BaseColor, {})
    scene.materials[1].setTexture(.Occlusion, {texture: 0})
    scene.materials[2].unlit = false
    scene.materials[2].setTexture(.BaseColor, {texture: 0})
    scene.materials[2].setTexture(.Occlusion, {texture: 0})

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    expect File.delete(path.toString())
    var world: RenderWorld
    world.extract(ref scene)
    var cells    = expect WorldStreaming.create(ref renderer, ref world)
    let identity = Matrix4x4.createIdentity()
    expect cells.prefetch(10, [{mesh: 0, transform: identity}])
    expect cells.prefetch(11, [{mesh: 1, transform: identity}])
    expect cells.prefetch(12, [{mesh: 2, transform: identity}])
    Swag.require(cells.trySetDetail(10, [11], false))
    let proxy = InstanceHandle{0, world.generations[0]}
    Swag.require(not cells.trySetDetail(10, [11], true))
    Swag.require(not cells.isReady(11, .SecondaryTextureFallbacks))

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().failed == 1)
    Swag.require(not cells.isReady(11) and not cells.isReady(12))
    Swag.require(cells.isReady(11, .SecondaryTextureFallbacks) and not cells.isReady(12, .SecondaryTextureFallbacks))
    Swag.require(not cells.trySetDetail(10, [11], true, readiness: .Strict))
    Swag.require(not cells.trySetDetail(10, [12], true) and world.contains(proxy))
    Swag.require(cells.trySetDetail(10, [11], true))
    Swag.require(not world.contains(proxy) and world.instanceCount() == 1)

    Swag.require(cells.trySetDetail(10, [11], false))
    Swag.require(not cells.advanceDetail(10, [11], true, 0.125, readiness: .Strict) and world.instanceCount() == 1)
    Swag.require(not cells.advanceDetail(10, [11], true, 0.125) and world.instanceCount() == 2)
    Swag.require(cells.advanceDetail(10, [11], true, 0.125) and world.instanceCount() == 1)
}

// A pack opened by a relative path keeps reading its own file once the current directory has
// changed, and one that is really missing fails to open.
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    discard writeWorldPack(ref files, "relative.swagpack", 4, 30)
    let previous = expect Directory.currentPath()
    var pack:    WorldPack
    var missing: Swag.Error
    scope
    {
        defer expect Directory.setCurrentPath(previous)
        expect Directory.setCurrentPath(files.directory)
        pack = expect WorldPack.open("relative.swagpack")
        discard catch WorldPack.open("absent.swagpack") into missing
    }

    Swag.require(not missing.isEmpty() and Path.isRooted(pack.path))
    Swag.require(not File.exists("relative.swagpack"), "the test needs a directory without the pack")
    var scene: Scene
    var world: RenderWorld
    world.extract(ref scene)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let mount = expect cells.mountPack(ref pack)
    let cell: [1] StreamCellPlacement = [{mount.firstMesh, Matrix4x4.createIdentity()}]
    expect cells.prefetch(1, cell)
    cells.setVisible(1, true)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1 and renderer.meshStreamingStats().resident == 1)
    Swag.require(cells.isReady(1))
}

// A cell switch edits image demand while the worker still owns the former cell's plan.
// The stale upload for the departed cell must be skipped when the plan comes back.
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    var pixels = Pixel.Image.create(4, 4, .RGBA8)
    pixels.fill(Pixel.Color.fromRgb(255, 0, 0))
    let png   = expect pixels.encode("cell.png")
    let bytes = unwrap png.toSlice()
    let path  = files.write("cell.png", bytes)
    var scene = texturedSquares(3, {})
    for _ in 3
    {
        addImageFile(ref scene, path)
    }

    var proceed = Sync.Event.create()
    var edited  = Sync.Event.create()
    var held, watchdog: Swag.Work
    var scheduler: StreamingScheduler
    scheduler.executor.start()
    defer scheduler.executor.close()
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.prefetch(0, [{0, Matrix4x4.createIdentity()}])
    expect cells.prefetch(2, [{2, Matrix4x4.createIdentity()}])

    let images = unwrap renderer.imageStreaming
    images.loader.waitFor(images.images[0].whole)
    images.loader.waitFor(images.images[2].whole)
    let planner = Memory.new!{ImagePlanner}()
    images.planner    = planner
    planner.scheduler = ref scheduler
    planner.demand.resize(3)
    planner.demandFrame = 1
    planner.demand[0] = {frame: 1, scale: 4, coverage: 0.25}
    planner.demand[2] = {frame: 1, scale: 4, coverage: 0.25}

    scope
    {
        let gate = ref proceed
        let done = ref edited
        scheduler.submit(ref held, func|gate|() { gate.wait() })
        images.startPlan(renderer.imageMemoryBudget, renderer.imageUploadBudget, trim: false, viewDemandOnly: true)
        Swag.require(planner.work.isPending())
        watchdog.submit(func|done, gate|()
        {
            discard expect done.waitFor(1_s)
            gate.signal()
        })

        defer
        {
            edited.signal()
            watchdog.wait()
            held.wait()
        }

        Swag.require(cells.remove(0))
        expect cells.prefetch(1, [{1, Matrix4x4.createIdentity()}])
        cells.setHandoffPriority(1, true)
        renderer.setImagePriority(1, 2)
        Swag.check(planner.work.isPending(), "changing cells waited for the image plan")
    }

    planner.work.wait()
    Swag.check(planner.ready and planner.uploads.count == 2, "the test needs uploads for the departed and retained cells")
    expect renderer.pumpStreaming(images, null, viewDemandOnly: true)
    planner.work.wait()
    Swag.require(images.images[0].stage == .Dormant and not images.images[0].residentBytes)
    Swag.require(images.images[1].priority == 2 and images.images[1].handoffRefs == 1)
    Swag.require(images.images[2].stage == .Complete and images.images[2].residentBytes > 0,
                 "an unrelated ready upload was discarded with the departed cell")
}
