#global private

using Core, Core.Math

const Camera = OrbitCamera{distance: 3, sceneRadius: 2, halfHeight: 1.15}
const Width  = 64_u32
const Height = 40_u32

func paintedPlacements()->Scene
{
    var result: #returntype
    // If the binding reads UV0 instead of UV1, both placements read the blue texel.
    let atlas: [32] u8 = [0, 0, 255, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255,
                         0, 0, 255, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255]
    result.images.add(Pixel.Image.create(8, 1, .RGBA8, atlas))
    result.samplers.add({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None, wrapS: .ClampToEdge, wrapT: .ClampToEdge})
    result.textures.add({image: 0, sampler: 0})
    result.materials.add(lambertian({0.7, 0.7, 0.7}))

    var surface = primitiveOf(0)
    addQuad(ref surface, {-0.65, -0.75, 0}, {1.3, 0, 0}, {0, 1.5, 0})
    surface.texCoordSets.resize(2)
    surface.texCoordSets[0].add([Vector2{0, 0}, {0, 0}, {0, 0}, {0, 0}])
    surface.texCoordSets[1].add([Vector2{0, 0}, {1, 0}, {1, 1}, {0, 1}])
    var parts: Array!{Primitive}
    parts.add(#move surface)
    placeMesh(ref result, #move parts)

    result.bakedIrradiance.add({map: {texture: 0, texCoord: 1, transform: {scale: {0.5, 1}}}, strength: 1.8})
    result.bakedIrradiance.add({map: {texture: 0, texCoord: 1, transform: {scale: {0.5, 1}, offset: {0.5, 0}}}, strength: 1.8})
    result.nodes[0].translation = {-0.8, 0, 0}
    result.nodes[0].bakedIrradiance = 0
    result.nodes.add({mesh: 0, translation: {0.8, 0, 0}, bakedIrradiance: 1})
    result.roots.add(1)
    return result
}

func checkAtlas(image: *const Pixel.Image)
{
    let left  = image.pixelColor(18, 20)
    let right = image.pixelColor(46, 20)
    Swag.require(left.r > 70 and left.g < 5 and left.b < 5)
    Swag.require(right.g > 70 and right.r < 5 and right.b < 5)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    rig.renderer.settings.environmentIntensity = 0
    expect rig.renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    for visibility in [false, true]
    {
        rig.renderer.settings.visibilityBuffer = visibility
        let image = expect rig.frame(ref world, Camera, Width, Height)
        checkAtlas(ref image)
    }

    let light = world.addLight({kind: .Point, color: {0, 0, 1}, intensity: 1.5, range: 1.4}, Matrix4x4.createTranslation({-0.8, 0, 0.6}))
    let left  = expect rig.frame(ref world, Camera, Width, Height)
    world.setLightTransform(light, Matrix4x4.createTranslation({0.8, 0, 0.6}))
    let right = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(left.pixelColor(18, 20).b > cast(u32, left.pixelColor(46, 20).b) + 15)
    Swag.require(right.pixelColor(46, 20).b > cast(u32, right.pixelColor(18, 20).b) + 15)
    Swag.require(left.pixelColor(18, 20).r == right.pixelColor(18, 20).r)
    Swag.require(left.pixelColor(46, 20).g == right.pixelColor(46, 20).g)

    // Refreshing visibility removes the old association before its slot can be reused.
    scene.nodes[0].visible = false
    world.refresh(ref scene, [0])
    Swag.require(world.irradianceSlots.count == 1)
    scene.nodes[0].visible = true
    world.refresh(ref scene, [0])
    Swag.require(world.irradianceSlots.count == 2)

    // Invalid atlas inputs leave the scene that was already uploaded drawable.
    scene.bakedIrradiance[0].map.texCoord = 2
    var refused = false
    catch { try rig.renderer.upload(ref scene) } as failure
    {
        refused = failure is Errors.InvalidFormatError
    }

    Swag.require(refused)
    discard expect rig.frame(ref world, Camera, Width, Height)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    let folder = CookDirectory.create("prism-lightmap-streaming")
    var scene = paintedPlacements()
    let path  = folder.file("atlas.png")
    let bytes = expect scene.images[0].encode(".png")
    expect File.writeAllBytes(path, bytes)
    scene.images[0] = {}
    scene.imageFiles.add({path: path, size: bytes.count()})
    rig.renderer.settings.environmentIntensity = 0
    expect rig.renderer.upload(ref scene)
    Swag.require(rig.renderer.bakedIrradianceTable.atlas.count == 1)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect rig.gpu.createTarget({width: Width, height: Height})
    defer rig.gpu.destroyTarget(target)
    drawViewUntil(rig.renderer, ref world, Camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1)
    let image = expect rig.frame(ref world, Camera, Width, Height)
    checkAtlas(ref image)

    rig.renderer.setImageStreamingActive(0, false)
    let absent = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(absent.pixelColor(18, 20).r < 5 and absent.pixelColor(46, 20).g < 5)
    Swag.require(rig.renderer.imageStreamingStats().resident == 0)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    scene.bakedIrradiance.clear()
    scene.nodes[0].bakedIrradiance = NoBakedIrradiance
    scene.nodes[1].bakedIrradiance = NoBakedIrradiance
    scene.images[0] = Pixel.Image.create(1, 1, .RGBA8, [0_u8, 255, 0, 255])
    let material = ref scene.materials[0]
    material.metallic = 1
    material.roughness = 0
    material.setTexture(.Reflection, {texture: 0})
    rig.renderer.settings.environmentIntensity = 0

    let primitive = ref scene.meshes[0].primitives[0]
    for primitive.positions.count
    {
        primitive.colors.add({1, 0.04, 1, 0})
    }

    var world: RenderWorld
    world.extract(ref scene)
    material.vertexColorChannels = .Alpha
    expect rig.renderer.upload(ref scene)
    let reflected = expect rig.frame(ref world, Camera, Width, Height)
    let green     = reflected.pixelColor(18, 20)
    Swag.require(green.g > 70 and green.r < 5 and green.b < 5)

    material.vertexColorChannels = .Rgb
    expect rig.renderer.upload(ref scene)
    let painted = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(cast(u32, painted.pixelColor(18, 20).g) + 25 < green.g)

    material.reflectionStrength = 0
    expect rig.renderer.upload(ref scene)
    let dark = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(dark.pixelColor(18, 20).g < 5)
}

struct AtlasTracePush
{
    scene: Shading.TraceScene
    image: u32
}

#[Swag.Shader(.Compute), Swag.Workgroup(2)]
func traceAtlas(push: AtlasTracePush)
{
    using Shading
    let index = Swag.Gpu.globalInvocationId().x
    let origin: F32x3 = [cast(f32, index) * 1.6 - 0.8, 0.12, 1]
    let direction: F32x3 = [0, 0, -1]
    var tracer = Tracer!{TraceMode.None}{scene: push.scene}
    let hit = tracer.closest(origin, direction, 2)
    var result: F32x4
    if hit.isFound()
    {
        let surface = push.scene.surface!{SurfaceParts.None}(hit, direction, 0.01)
        result = withAlpha(push.scene.indirectLight(ref surface, -direction, 0), surface.irradiance.w)
    }

    Swag.Gpu.store(imageAt!{.Rgba16F}(push.image), [cast(s32, index), 0], result)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    rig.renderer.settings.environmentIntensity = 0
    rig.renderer.settings.screenSpace.enabled = true
    rig.renderer.settings.tracedReflections.enabled = true
    expect rig.renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    discard expect rig.frame(ref world, Camera, Width, Height)

    let traced = ref rig.renderer.rayScene
    Swag.require(traced.frame.irradiance.x != 0 and traced.frame.irradiance.y != 0)
    Swag.require(traced.orderedIrradiance[0] != traced.orderedIrradiance[1])
    var trial: StageTrial
    trial.device = rig.device
    trial.addImage(2, 1, .Rgba16Float)
    trial.run!{AtlasTracePush}({compute: Swag.shaderOf(traceAtlas)}, {scene: rig.renderer.rayScene.tables()}, func(push: *AtlasTracePush, tables: [..] const u32)
    {
        push.image = tables[0]
    }, [1, 1, 1])
    let colors = cast([*] const Vector4, trial.results[0].storage())
    for pixel in 2
    {
        let color = colors[pixel]
        let bright = pixel == 0 ? color.x : color.y
        let dark   = pixel == 0 ? color.y : color.x
        Swag.require(bright > 0.3 and dark < 0.01 and color.w == 1, Format.toString("Ray % returned %", pixel, color))
    }
}
