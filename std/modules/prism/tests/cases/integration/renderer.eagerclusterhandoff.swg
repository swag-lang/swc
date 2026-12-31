#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// An eager mesh starts with ordinary indexed geometry. The same renderer must
// keep drawing it when the first streamed level retires those vertex buffers.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().indirectCount or not Renderer.supportsInstanceCulling(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString())
    Swag.require(scene.meshes[0].primitives[0].deferred.isEmpty())

    var world: RenderWorld
    world.extract(ref scene)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(75)}
    let target = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4,
                                               cook: {directory: directory, racyWindow: 0}})
    expect renderer.setEnvironment(Pixel.Image.create(8, 4, .RGBF32), {cubeSize: 16, specularSize: 16, sheenSize: 16})
    renderer.settings.headlight        = 1
    renderer.settings.shadows.enabled  = false
    renderer.settings.solarSky.enabled = false
    renderer.settings.gpuCulling       = true
    renderer.settings.visibilityBuffer = true
    renderer.settings.softwareRaster   = false
    renderer.settings.meshShaders      = false
    renderer.settings.samples          = 1
    renderer.viewState.gpuCulling.cut.cameraGates = false
    renderer.setMeshLevelError(0)
    renderer.setMeshLevelFade(0)

    expect renderer.upload(ref scene)
    Swag.require(renderer.meshStreamingStats().primitives == 1)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.primitives[0].indices.isValid())
    let original = expect Prism.readTarget(gpu, target)
    let before   = original.pixelColor(48, 48)
    Swag.require(before.r or before.g or before.b)

    drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool
    {
        return renderer.primitives[0].levelCount > 0 and renderer.viewState.gpuCulling.clusters
    })
    let draw = cameraCutDraws(gpu, ref renderer)
    Swag.require(not renderer.primitives[0].indices.isValid() and draw.clusters > 0 and draw.classic == 0)
    let streamed = expect Prism.readTarget(gpu, target)
    let after    = streamed.pixelColor(48, 48)
    Swag.require(after.r or after.g or after.b)
    Swag.require(device.stats().validationMessages == 0)
}

// Compare a cutout cooked from decoded geometry with the same cutout cooked
// from file ranges into raw pages. Exercise its visible cut, shadows and picking around a
// switch to a solid material and back to the cutout.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Size = 96_u32
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var files = documentFiles()
    let path   = writeMaskedWavesDocument(ref files, 144, 0.02, filtered: false)
    var eager  = expect Scene.load(path)
    var ranges = expect Scene.load(path, {deferMeshBuffers: true})
    for scene in [ref eager, ref ranges]
    {
        var solid = scene.materials[0]
        solid.alphaMode = .Opaque
        scene.materials.add(#move solid)
        scene.variants.add("Solid")
        scene.meshes[0].primitives[0].variants.add({variant: 0, material: 1})
    }

    var world: RenderWorld
    world.extract(ref eager)
    discard world.addLight({kind: .Directional, intensity: 2},
                           Matrix4x4.createLookAt({0, 0, 0}, {0.4, -1, 0.2}, {0, 1, 0}).inverted())
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 1.5, sceneRadius: 2, pitch: Angle.fromDegrees(75)}

    var reference: Pixel.Image
    var expected: [5] bool
    for deferred in [false, true]
    {
        let scene = deferred ? ref ranges : ref eager
        var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4,
                                                   cook: {directory: directory, racyWindow: 0, textures: false, rawMeshPages: deferred}})
        renderer.settings.toneMapper       = .Clamp
        renderer.settings.solarSky.enabled = false
        renderer.settings.shadows.enabled  = true
        renderer.settings.samples          = 1
        renderer.settings.environmentIntensity = 0
        renderer.settings.gpuCulling       = false
        expect renderer.upload(scene)
        Swag.require(renderer.meshStreamingStats().primitives == 1, "the cutout must be eligible from either importer path")
        renderer.setMeshLevelError(1)
        renderer.setMeshShadowLevelError(1)
        renderer.setMeshLevelFade(0)
        drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)

        let stats = renderer.meshStreamingStats()
        Swag.require(stats.shadowTriangles > 0)
        Swag.require((stats.mappedPageUploadBytes > 0) == deferred)
        let mesh = ref (unwrap renderer.meshStreaming).meshes[0]
        Swag.require(not mesh.clusters.isEmpty())
        for ref cluster in mesh.clusters.clusters
        {
            Swag.require(cluster.uploadReady == deferred)
        }

        let image = expect Prism.readTarget(gpu, target)
        if not deferred
        {
            var covered = 0_u32
            for y in Size
            {
                for x in Size
                {
                    let color = image.pixelColor(x, y)
                    covered += color.r or color.g or color.b ? 1 : 0
                }
            }

            Swag.require(covered > Size * Size / 4 and covered < 3 * Size * Size / 4)
            reference = image
        }
        else
        {
            let different = countDifferent(reference, image, 1)
            Console.printf("decoded and deferred cutout clusters: % pixels differ by more than one code value\n", different)
            Swag.require(different <= Size * Size / 100)
        }

        var hits = 0_u32
        for x, index in [32_u32, 40, 48, 56, 64]
        {
            let hit = expect renderer.pickPixel(ref world, camera, Size, Size, x, Size / 2)
            if hit.isValid()
            {
                hits += 1
                Swag.require(hit.instance == world.instanceOf(0))
            }

            if not deferred
            {
                expected[index] = hit.isValid()
            }
            else
            {
                Swag.require(hit.isValid() == expected[index])
            }
        }

        Swag.require(hits > 0 and hits < expected.count, "picking samples must include both the cutout and its holes")

        expect renderer.setVariant(scene, 0)
        drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        for x in [32_u32, 40, 48, 56, 64]
        {
            let hit = expect renderer.pickPixel(ref world, camera, Size, Size, x, Size / 2)
            Swag.require(hit.isValid() and hit.instance == world.instanceOf(0))
        }

        expect renderer.setVariant(scene, NoVariant)
        drawClustersUntil(ref renderer, ref world, camera, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0)
        let restored = expect Prism.readTarget(gpu, target)
        Swag.require(countDifferent(image, restored, 1) <= Size * Size / 100, "restoring the cutout must restore its shading and coverage")
    }

    Swag.require(device.stats().validationMessages == 0)
}
