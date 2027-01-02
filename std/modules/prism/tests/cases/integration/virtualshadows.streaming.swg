#global private

using Core, Core.Math

func streamingCasterScene(path: String, filtered: bool)->Scene
{
    var scene: #returntype
    scene.materials.add({baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    addBoxNode(ref scene, {-9, -0.2, -9}, {9, 0, 9})
    addBoxNode(ref scene, {1.8, 0, 0.3}, {2.3, 0.8, 0.8})

    var caster = Material{metallic: 0, roughness: 1, doubleSided: true}
    if filtered
    {
        caster.diffuseTransmission = {factor: 0.6, color: {1, 1, 1}}
        caster.setTexture(.DiffuseTransmissionColor, {texture: 0})
    }
    else
    {
        caster.alphaMode = .Mask
        caster.alphaCutoff = 0.5
        caster.setTexture(.BaseColor, {texture: 0})
    }

    scene.materials.add(caster)
    scene.samplers.add({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    scene.textures.add({image: 0, sampler: 0})
    addImageFile(ref scene, path)

    var quad = primitiveOf(1)
    addQuad(ref quad, {-1.65, 1.15, -0.8}, {0, 0, 1.3}, {1.3, 0, 0})
    var uv: Array!{Vector2}
    uv.add([{0, 0}, {0, 1}, {1, 1}, {1, 0}])
    quad.texCoordSets.add(#move uv)
    var sheet: Mesh
    sheet.primitives.add(#move quad)
    let mesh = cast(u32, scene.meshes.count)
    scene.meshes.add(#move sheet)
    scene.roots.add(cast(u32, scene.nodes.count))
    scene.nodes.add({mesh: mesh})

    scene.lights.add({kind: .Directional, intensity: 1})
    scene.roots.add(cast(u32, scene.nodes.count))
    scene.nodes.add({light: 0, hasMatrix: true, matrix: lightAt({}, {1, -1, 0.25})})
    return scene
}

func settledCasterImage(renderer: *Renderer, world: *RenderWorld, camera: OrbitCamera, target: TargetHandle)
    ->struct {image: Pixel.Image, invalidated: u32, drawn: u32, cached: u32}
{
    var result: #returntype
    var quiet = 0_u32
    for _ in 24
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
        result.image = expect Prism.readTarget(renderer.device, target)
        let pages = renderer.virtualShadowStats()
        result.invalidated += pages.invalidated
        result.drawn       += pages.drawn
        result.cached       = pages.cached
        let settled = pages.primed != 0 and pages.cached != 0 and pages.drawn == 0 and pages.invalidated == 0 and pages.waiting == 0 and pages.deferred == 0
        quiet = settled ? quiet + 1 : 0
        if quiet >= 2
        {
            return result
        }
    }

    Swag.require(false, "virtual caster pages did not settle")
    return result
}

// A static caster's texture changes its own virtual pages both on arrival and eviction.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    if Swag.jit()
    {
        return
    }

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 192, height: 192})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 5.5, pitch: Angle.fromDegrees(55), sceneRadius: 10}
    var files = documentFiles()
    var mask = checkerAlpha(64, 16)
    let data = expect mask.encode("caster.ktx2")
    let path = files.write("caster.ktx2", unwrap data.toSlice())

    for filtered in [false, true]
    {
        var scene = streamingCasterScene(path, filtered)
        var world: RenderWorld
        world.extract(ref scene)
        var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false},
                                                    brdfTableSize: 8, brdfTableSamples: 4})
        renderer.settings = lightingSettings()
        renderer.settings.samples = 1
        renderer.settings.shadows.virtual = {enabled: true, poolSize: 1536, fullPagesPerFrame: 128, levelBias: -1}
        expect renderer.upload(ref scene)

        let loader = ref renderer.imageStreaming!.loader
        let dispatcher = unwrap loader.dispatcher
        var gate = Sync.Event.create()
        var blocked: Swag.Work
        blocked.submit(func|ref gate|() { gate.wait() }, executor: ref dispatcher.executor)
        defer
        {
            gate.signal()
            blocked.wait()
        }

        // The camera holds a surface whose first level is on its way: the placeholder frame is that
        // of a texture nothing asks for, which draws the neutral texel.
        renderer.setImagePriority(0, 0)
        renderer.setImageStreamingActive(0, true)
        let placeholder = settledCasterImage(ref renderer, ref world, camera, target)
        renderer.setImagePriority(0, 1)
        Swag.require(renderer.imageStreamingStats().drawable == 0 and placeholder.drawn > 0 and placeholder.cached > 0)

        gate.signal()
        blocked.wait()
        for active in [true, false]
        {
            renderer.setImageStreamingActive(0, active)
            renderer.finishFrames()
            Threading.waitUntil("the requested caster binding is published", func|renderer = ref renderer, active|()->bool
            {
                discard expect renderer.serviceStreaming()
                return renderer.imageStreamingStats().drawable == (active ? 1_u32 : 0_u32) and renderer.isStreamingSettled()
            })

            let refreshed = settledCasterImage(ref renderer, ref world, camera, target)
            renderer.shadows.virtual.invalidateDrawn()
            let forced = settledCasterImage(ref renderer, ref world, camera, target)
            Console.printf("caster streaming: filter=% active=% invalidated=% selective draws=% forced draws=%\n",
                           filtered, active, refreshed.invalidated, refreshed.drawn, forced.drawn)
            Swag.require(refreshed.image.pixels.toSlice() == forced.image.pixels.toSlice(), "cached caster pages disagree with a full redraw")
            Swag.require(refreshed.invalidated > 0 and refreshed.drawn > 0, "publishing the caster texture left its pages cached")
            Swag.require(refreshed.invalidated < forced.drawn and refreshed.drawn < forced.drawn, "publishing the caster texture redrew unrelated pages")
            let restored = refreshed.image.pixels.toSlice() == placeholder.image.pixels.toSlice()
            Swag.require(restored == not active, "the rendered scene did not follow the caster binding")
        }
    }
}
