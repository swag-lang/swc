#global private

using Core, Core.Math

// A regional proxy feeds the same seeded GPU cut whether its catalog is
// mounted late or loaded before uploading the scene.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount
    {
        reportSkippedCase()
        return
    }

    var files = documentFiles()
    let path  = Path.combine(files.directory, "waves.hlod")
    files.names.add("waves.hlod")
    let waves = writeWavesDocument(ref files, 144, 0.06)
    var catalog = expect Scene.load(waves.toString())
    var base = texturedSquares(1, {})
    base.roots.clear()
    base.materials[0].setTexture(.BaseColor, {})
    catalog.materials = base.materials
    catalog.meshes[0].primitives[0].material = 0

    const CellSize = 128
    var leaves: [1] HlodCell
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    discard expect catalog.buildHlodLevel(leaves, CellSize, ratio: 1, storagePath: path.toString(), cook: {enabled: false})
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let camera = OrbitCamera{distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(60)}

    var reference: Pixel.Image
    var expected: Array!{bool}
    for mounted in [false, true]
    {
        var scene = base
        var blocks: Array!{HlodCell}
        if not mounted
        {
            blocks = expect scene.loadHlodLevel(path.toString(), CellSize)
        }

        var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: directory, racyWindow: 0}})
        renderer.settings.toneMapper = .Clamp
        renderer.settings.gpuCulling = true
        renderer.settings.solarSky.enabled = false
        renderer.settings.shadows.enabled = false
        renderer.viewState.gpuCulling.cut.cameraGates = false
        renderer.setMeshLevelError(1)
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        var cells = expect WorldStreaming.create(ref renderer, ref world)
        expect cells.setGridOrigin({}, CellSize)
        if mounted
        {
            var region = expect HlodRegion.open(path.toString(), CellSize)
            blocks = expect cells.mountHlod(ref region)
        }

        Swag.require(blocks.count == 1 and blocks[0].placements[0].mesh == 1)
        expect cells.prefetchHlod(0, ref blocks[0])
        Swag.require(cells.setVisible(0, true))
        drawClustersUntil(ref renderer, ref world, camera, target, func(r: *Renderer)->bool => r.seedsClusterCut(1))

        Swag.require(renderer.viewState.gpuCulling.seeded, "the resident HLOD proxy did not seed its GPU cut")
        let draws = cameraCutDraws(gpu, ref renderer).clusters
        Swag.require(draws > 0)
        Console.printf("HLOD loaded after upload: %, cluster draws: %\n", mounted, draws)
        let streaming = unwrap renderer.meshStreaming
        let mesh = ref streaming.meshes[streaming.byPrimitive[1]]
        var resident: Array!{bool}
        for cluster in mesh.clusters.clusters
        {
            resident.add(cluster.resident)
        }

        let image = expect Prism.readTarget(gpu, target)
        if not mounted
        {
            Swag.require(image.pixelColor(48, 48).argb != Pixel.Argb.Black)
            reference = image
            expected = #move resident
        }
        else
        {
            Swag.require(image.pixels.toSlice() == reference.pixels.toSlice())
            Swag.require(resident.toSlice() == expected.toSlice())
        }
    }
}
