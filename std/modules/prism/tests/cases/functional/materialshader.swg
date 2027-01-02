#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const PaintedMaterial = """
    func displaceMaterial(input: *const MaterialShaderInput)->F32x3
    {
        let mask = sampleMaterialTextureAt(input, 39, input.texCoords[0], splat2(0), splat2(0))
        return [input.time * (1 - mask.g), 0, 0]
    }

    func shadeMaterial(input: *const MaterialShaderInput, surface: *MaterialShaderSurface)
    {
        let uv: F32x2 = [input.parameters.x + input.extraParameters.x + input.objectOrigin.x * 2 + input.cameraPosition.x * 4, 0.5]
        let sample = sampleMaterialTexture(input, .ShaderColor3, uv, splat2(0), splat2(0))
        let mask = sampleMaterialTexture(input, .ShaderData6, uv, splat2(0), splat2(0))
        let detail = sampleMaterialTextureAt(input, 39, uv, splat2(0), splat2(0))
        let absent = sampleMaterialTextureAt(input, 40, uv, splat2(0), splat2(0))
        surface.baseColor = sample.xyz * mask.r * (1 - detail.g) * absent.xyz
        surface.emission = [0, 4, 0]
        surface.tangentNormal = [0.25, 0, 1]
    }
    """

// The codec's source changes a real raster draw, and the same source hits the ordinary cook cache.
#test
{
    var scene: Scene
    let shader = scene.addMaterialShader("Paint", PaintedMaterial)
    Swag.require(scene.addMaterialShader("Paint instance", PaintedMaterial) == shader)
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, [255_u8, 0, 0, 128, 0, 0, 255, 255]))
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, [128_u8, 0, 0, 255, 255, 0, 0, 255]))
    scene.textures.add({image: 0})
    scene.textures.add({image: 1})
    var material = Material{materialShader: shader, displacementExtent: 2, materialShaderParameters: {0.75, 0, 0, 0}, metallic: 0}
    material.setTexture(.ShaderColor3, {texture: 0})
    material.setTexture(.ShaderData6, {texture: 1})
    // The indexed table extends beyond the fixed map mask. Missing entries read white.
    material.shaderTextures.resize(39)
    material.shaderTextures.add({texture: 1})
    scene.materials.add(#move material)
    addSquare(ref scene, 1, 0, 0)
    scene.nodes[0].translation = {-0.25, 0, 0}
    var sampler = AnimationSampler{components: 1}
    sampler.times.add([0_f32, 1_f32])
    sampler.values.add([0_f32, 0.5_f32])
    var clip: Animation
    clip.samplers.add(#move sampler)
    clip.channels.add({target: 0, path: .MaterialShaderParameter, sampler: 0, parameterIndex: 4})
    scene.animations.add(#move clip)

    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    var renderer = expect Renderer.create(device, {quality: .Reference, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.mode = .Neutral
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)

    let registered = renderer.materials[0].materialShader
    Swag.require(registered != 0)
    let primitive = ref renderer.primitives[0]
    let pipeline = expect renderer.pipelineFor(primitive, .Opaque, false, false)
    let key = renderer.pipelines.key(pipeline)
    Swag.require(key.materialShader == registered and renderer.pipelines.find(key.fallback()) != pipeline)

    let gpu: Prism.IDevice = device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    Swag.require(world.hasDisplacedSurface(0) and world.isMoving(0))
    Swag.require(world.boxes[0].extent.x >= 3)
    expect renderer.render(ref world, frontCamera(), target, {0, 0, 0, 1})
    let image = expect Prism.readTarget(device, target)
    let color = image.pixelColor(32, 32)
    Swag.require(cast(u32, color.r) > cast(u32, color.g) + 20 and cast(u32, color.r) > cast(u32, color.b) + 20)

    // A translated square leaves the center uncovered in both depth and color.
    discard expect renderer.renderPickingPrepared(ref world, null, {camera: frontCamera(), target: target, settings: renderer.settings,
                                            background: {0, 0, 0, 1}, waterTime: 2})
    let vacated = (expect Prism.readTarget(device, target)).pixelColor(32, 32)
    Swag.require(vacated.r < 10 and vacated.b < 10)

    var moved = frontCamera()
    moved.target.x = 0.125
    expect renderer.render(ref world, moved, target, {0, 0, 0, 1})
    let secondImage = expect Prism.readTarget(device, target)
    let secondColor = secondImage.pixelColor(32, 32)
    Swag.require(cast(u32, secondColor.b) > cast(u32, secondColor.r) + 20)
    Swag.require(secondColor.b > color.r)
    Swag.require(renderer.materials[0].materialShader == registered)

    let rig = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.evaluate(ref world)
    pose.players.add({clip: 0, time: 1, looping: false})
    pose.evaluate(ref world)
    expect renderer.render(ref world, frontCamera(), target, {0, 0, 0, 1})
    let animated = (expect Prism.readTarget(device, target)).pixelColor(32, 32)
    Swag.require(cast(u32, animated.b) > cast(u32, animated.r) + 20)
    pose.players.clear()
    pose.evaluate(ref world)

    renderer.settings.mode = .Lit
    renderer.settings.environmentIntensity = 0
    expect renderer.render(ref world, moved, target, {0, 0, 0, 1})
    let lit = (expect Prism.readTarget(device, target)).pixelColor(32, 32)
    Swag.require(cast(u32, lit.g) > cast(u32, lit.r) + 20 and cast(u32, lit.g) > cast(u32, lit.b) + 20)

    scene.materials[0].unlit = true
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    expect renderer.render(ref world, moved, target, {0, 0, 0, 1})
    let unlit = (expect Prism.readTarget(device, target)).pixelColor(32, 32)
    Swag.require(cast(u32, unlit.b) > cast(u32, unlit.r) + 20 and cast(u32, unlit.b) > cast(u32, unlit.g) + 20)

    // Cook the lit G-buffer and visibility stages as well as the forward path above.
    scene.materials[0].unlit = false
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    let directory = emptyTestDirectory("material-shader")
    defer discard catch Directory.delete(directory, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers}})
    for pass in [ShadingPass.GBuffer, .Shadow, .Depth, .Picking]
    {
        var variant = ShaderKey.forPass(renderer.primitives[0].key, pass, false, false)
        variant.materialShader = registered
        let stages = renderer.forwardShaders(variant)
        let words = expect cache.load(Gpu.ShaderTextSource{text: stages.vertex, stage: .Vertex})
        Swag.require(words[0] == Gpu.ShaderSpirvMagic)
        let clustered = renderer.forwardShaders(variant, mesh: true)
        let meshWords = expect cache.load(Gpu.ShaderTextSource{text: clustered.mesh, stage: .Mesh})
        Swag.require(meshWords[0] == Gpu.ShaderSpirvMagic)
    }

    for pass in [ShadingPass.GBuffer, .VisibilityResolve]
    {
        var variant = ShaderKey.forPass(renderer.primitives[0].key, pass, false, false)
        variant.materialShader = registered
        let stages = renderer.forwardShaders(variant)
        let source = Gpu.ShaderTextSource{text: stages.fragment, stage: .Fragment}
        Swag.require(cache.find(source).origin == .Missing)
        let words = expect cache.load(source)
        Swag.require(words[0] == Gpu.ShaderSpirvMagic)
        Swag.require(cache.find(source).origin == .Found)
    }
}

// A surface keeps its last pipeline while the one of its next lights, textures or fade is built, never one
// of another geometry, and never one that reads a probe volume the frame no longer has.
#test
{
    const Plain = ShaderKey.VertexColorBit | 3
    let own     = ShaderKey{ShaderKey.forPass(Plain, .Opaque, false, false).bits, materialShader: 1}
    func toggled(key: ShaderKey, bits: u64)->ShaderKey => {key.bits ^ bits, key.drawPages, key.virtualBaseColor, key.materialShader}
    Swag.require(own.sharesLook(toggled(own, 1)) and own.sharesLook(toggled(own, ShaderKey.LevelFadeBit)))
    Swag.require(own.sharesLook(toggled(own, ShaderKey.NoShadowMapsBit)) and toggled(own, ShaderKey.PunctualOnlyBit).sharesLook(own))
    Swag.require(own.sharesLook(toggled(own, ShaderKey.ProbesBit)) and not toggled(own, ShaderKey.ProbesBit).sharesLook(own))
    Swag.require(not own.sharesLook(toggled(own, ShaderKey.PagedBit)) and not own.sharesLook(own.fallback()))
}

// The neutral permutation is known by its key, whatever the state and the geometry it draws.
#test
{
    for pass in [ShadingPass.Opaque, .GBuffer]
    {
        let bits = ShaderKey.forPass(ShaderKey.VertexColorBit | 3, pass, false, false).bits | ShaderKey.PagedBit
        let own  = ShaderKey{bits, materialShader: 1}
        Swag.require(not own.isNeutral() and not ShaderKey{bits}.isNeutral())
        Swag.require(own.fallback().isNeutral())
        Swag.require(ShaderKey{own.fallback().bits | ShaderKey.DoubleSidedBit | ShaderKey.samplesBits(1)}.isNeutral())
    }
}
