#global private

using Core, Core.Math

// Reuses holes around live instances and extends the world. The parallel copy must
// publish every slot in placement order with its new generation and offset.
#[Swag.TestTag("stress")]
#test
{
    const Count = 32_769_u64
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)

    let pose = Matrix4x4.createIdentity()
    let hole = world.add(0, pose)
    let kept = world.add(0, pose)
    world.remove(hole)
    var placements: Array!{StreamCellPlacement}
    placements.reserve(Count)
    for index in Count
    {
        placements.add({0, Matrix4x4.createTranslation({cast(f32, index), 0, 0})})
    }

    let coordinate = WorldCell{2, -3}
    let cellId     = coordinate.id()
    let offset     = Vector3{48, 0, -72}
    expect cells.setGridOrigin({}, 24)
    expect cells.prefetchCell(coordinate, placements.toSlice())
    var previous: InstanceHandle = hole
    for pass in 4
    {
        var budget = WorldCellActivationBudget{Count, Swag.U64.Max}
        Swag.require(cells.prepareActivation(cellId, ref budget) and world.instanceCount() == 1)
        let before = world.changeCursor()
        Swag.require(cells.setVisible(cellId, true) and world.instanceCount() == Count + 1)
        let instances = (unwrap cells.cells.tryFind(cellId)).value.instances.toSlice()
        Swag.require(world.contains(kept) and not world.contains(previous) and instances[0].slot == hole.slot)
        if pass
        {
            var changed: Array!{u32}
            Swag.require(world.changedSlots(before, ref changed) and changed.count == Count)
            for instance, index in instances
            {
                Swag.require(changed[index] == instance.slot)
            }
        }

        for instance, index in instances
        {
            Swag.require(world.contains(instance) and world.transform(instance) == placements[index].translated(offset))
        }

        previous = instances[0]
        Swag.require(cells.setVisible(cellId, false) and world.instanceCount() == 1 and not world.contains(previous))
    }
}

// Repeated boundary crossings and jumps keep only the current corridor active. The catalog
// would exceed the geometry budget if every cell kept its first drawable geometry.
#[Swag.TestTag("stress")]
#test
{
    const Meshes     = 384
    const Ahead      = 4_u64
    const MeshBudget = 32 * 1024_u64
    const TailBytes  = 87_380_u64
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, Meshes, 1)
    let image = writeLevelsFile()
    defer catch File.delete(image.toString())
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.roots.clear()
    addImageFile(ref scene, image)
    scene.textures.add(Texture{image: 0})
    var material: Material
    material.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(material)
    for ref mesh in scene.meshes
    {
        mesh.primitives[0].material = 0
    }

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.setMeshMemoryBudget(MeshBudget)
    renderer.setImageMemoryBudget(TailBytes)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells  = expect WorldStreaming.create(ref renderer, ref world)
    let origin = Matrix4x4.createIdentity()
    var camera: OrbitCamera
    camera.fit(squareBounds(0))

    var previous = cast(u64, Meshes)
    for step in 48_u64
    {
        let next = step / 12 * 96 + step % 12
        for id in previous until previous + Ahead where id < next or id >= next + Ahead
        {
            cells.remove(id)
        }

        for id in next until next + Ahead
        {
            if id < previous or id >= previous + Ahead
            {
                let placement: [1] StreamCellPlacement = [{cast(u32, id), origin}]
                expect cells.prefetch(id, placement)
            }

            cells.setVisible(id, id != next + Ahead - 1)
        }

        expect renderer.render(ref world, camera, target, {})
        let geometry = renderer.meshStreamingStats()
        let textures = renderer.imageStreamingStats()
        Swag.require(geometry.primitives == Meshes and geometry.active == Ahead and geometry.resident <= Ahead)
        Swag.require(geometry.residentBytes <= MeshBudget and
                     textures.resident <= TailBytes and
                     textures.active == 1)
        Swag.require(world.instanceCount() == Ahead - 1 and world.slotCount() == Ahead - 1)
        previous = next
    }

    drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == Ahead)
    let last = renderer.meshStreamingStats()
    Swag.require(last.residentBytes * Meshes / Ahead > MeshBudget)
    cells.clear()
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.meshStreamingStats().residentBytes == 0 and renderer.imageStreamingStats().resident == 0)
}

// A large retained set can go from full detail to coarse geometry in a single frame.
// A newly visible primitive at the end of the catalog wins the last available level.
#[Swag.TestTag("stress")]
#test
{
    const Count = 4096_u32
    const Base  = Count * 128_u64
    let streaming = MeshStreaming.create(null, false)
    defer MeshStreaming.close(streaming)
    for index in Count
    {
        var mesh = StreamedMesh{stage: .Levels, resident: 0, drawn: 0}
        mesh.levels.add(StreamedMeshLevel{bytes: 512, indexCount: 3})
        mesh.levels.add(StreamedMeshLevel{bytes: 256, indexCount: 3, error: 1})
        mesh.levels.add(StreamedMeshLevel{bytes: 128, indexCount: 3, error: 2})
        streaming.meshes.add(#move mesh)
        streaming.active.add(cast(u32, index))
    }

    let last = ref streaming.meshes[Count - 1]
    last.seen  = true
    last.scale = 100
    streaming.plan(Base * 7 + 64)
    Swag.require(streaming.planScratch.keys.isEmpty() and streaming.clusterBudget == 64)
    for ref mesh in streaming.meshes
    {
        Swag.require(mesh.target == 0)
    }

    streaming.plan(Base + 256)
    Swag.require(last.target == 1 and not streaming.clusterBudget)
    for index in Count - 1
    {
        Swag.require(streaming.meshes[index].target == 2)
    }

    streaming.plan(Base)
    Swag.require(streaming.planScratch.keys.isEmpty() and not streaming.clusterBudget)
    for ref mesh in streaming.meshes
    {
        Swag.require(mesh.target == 2)
    }
}

// Traverse two distant regions of the same sparse grid. Reuse shared geometry across
// crossings, change origin every 32 cells and discard the old corridor on a teleport.
#[Swag.TestTag("stress")]
#test
{
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    scene.materials[0].setTexture(.BaseColor, {})
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    var previous:   Array!{WorldCell}
    var wanted:     Array!{WorldCell}
    var ids:        HashSet!{u64}
    for step in 1024
    {
        let base    = step < 512 ? -2_000_000_000_s32 : 2_000_000_000_s32
        let x       = cast(s32, step % 512)
        let current = WorldCell{base + x, base - x}
        if step % 32 == 0
        {
            expect cells.setGridOrigin(current, 128)
        }

        let nearby = current.plan({current.x + 100, current.z - 100}, ref wanted)
        Swag.require(nearby == 9 and wanted.count == 29)
        ids.clear()
        for cell in wanted
        {
            discard ids.add(cell.id())
        }

        Swag.require(ids.count == wanted.count)
        for cell in previous where not ids.contains(cell.id())
        {
            Swag.require(cells.remove(cell.id()))
        }

        var added = 0
        for cell, index in wanted
        {
            if not cells.contains(cell.id())
            {
                expect cells.prefetchCell(cell, placements)
                added += 1
            }

            Swag.require(cells.setVisible(cell.id(), index < nearby))
        }

        Swag.require(added == (step % 512 == 0 ? 29 : 5))
        Swag.require(world.instanceCount() == nearby and world.slotCount() == nearby)
        previous.clear()
        previous.add(wanted.toSlice())
    }

    cells.clear()
    Swag.require(not world.instanceCount() and not world.slotCount())
}

// Repeated handoffs must reuse the same slots. A late missing child cannot disturb
// the proxy, and selecting the same group twice must not invalidate depth feedback.
#[Swag.TestTag("stress")]
#test
{
    const Count = 256_u64
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    scene.materials[0].setTexture(.BaseColor, {})
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let proxy: [1] StreamCellPlacement = [{0, Matrix4x4.createScale({16, 16, 1})}]
    expect cells.prefetch(0, proxy)
    cells.setVisible(0, true)
    var children: [Count] u64
    for index in Count
    {
        children[index] = index + 1
    }

    let initial = world.depthRevision
    for id, index in children
    {
        let x = cast(f32, index % 16) * 2 - 15
        let y = cast(f32, index / 16) * 2 - 15
        let placement: [1] StreamCellPlacement = [{0, Matrix4x4.createTranslation({x, y, 0})}]
        Swag.require(not cells.trySetDetail(0, children, true))
        Swag.require(world.depthRevision == initial and world.instanceCount() == 1)
        expect cells.prefetch(id, placement)
    }

    for _ in 64
    {
        Swag.require(cells.trySetDetail(0, children, true))
        Swag.require(world.instanceCount() == Count and world.slotCount() == Count)
        let revision = world.depthRevision
        Swag.require(cells.trySetDetail(0, children, true) and world.depthRevision == revision)
        Swag.require(cells.trySetDetail(0, children, false))
        Swag.require(world.instanceCount() == 1 and world.slotCount() == 1)
    }

    // The engine can also change a single cell outside the group selection.
    Swag.require(cells.trySetDetail(0, children, true))
    cells.setVisible(children[Count - 1], false)
    Swag.require(world.instanceCount() == Count - 1)
    Swag.require(cells.trySetDetail(0, children, true) and world.instanceCount() == Count)
    cells.setVisible(0, true)
    Swag.require(world.instanceCount() == Count + 1)
    Swag.require(cells.trySetDetail(0, children, true) and world.instanceCount() == Count)

    cells.clear()
    Swag.require(not world.instanceCount() and not renderer.cellMeshRefs[0])
}
