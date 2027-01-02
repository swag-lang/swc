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
    result.nodes[0].translation     = {-0.8, 0, 0}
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

// Incremental hand-offs carry lightmap bindings across two relays, including slot reuse,
// a binding-only refresh and truncation of the bound tail slot.
#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    rig.renderer.settings.environmentIntensity = 0
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    var source, mirror, frame: RenderWorld
    source.extract(ref scene)
    var handoff, relay: WorldHandoff
    let original = source.instanceOf(0)
    let tail     = source.instanceOf(1)

    for step in 4
    {
        switch step
        {
        case 1:
            scene.nodes[0].visible = false
            source.refresh(ref scene, [0])
            scene.nodes[0].visible = true
            scene.nodes[0].bakedIrradiance = NoBakedIrradiance
            source.refresh(ref scene, [0])
            let replaced = source.instanceOf(0)
            Swag.require(replaced.slot == original.slot and replaced.generation != original.generation)
        case 2:
            scene.nodes[0].bakedIrradiance = 1
            source.refresh(ref scene, [0])
        case 3:
            scene.nodes[1].visible = false
            source.refresh(ref scene, [1])
            Swag.require(source.slotCount() == tail.slot)
        }

        Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
        Swag.require(relay.publish(ref mirror) and relay.receive(ref frame) == 1)
        let binding = source.bakedIrradianceOf(original.slot)
        Swag.require(mirror.bakedIrradianceOf(original.slot) == binding and frame.bakedIrradianceOf(original.slot) == binding)
        Swag.require(mirror.bakedIrradianceOf(tail.slot) == source.bakedIrradianceOf(tail.slot) and
                     frame.bakedIrradianceOf(tail.slot) == source.bakedIrradianceOf(tail.slot))
        let image = expect rig.frame(ref frame, Camera, Width, Height)
        let left  = image.pixelColor(18, 20)
        let right = image.pixelColor(46, 20)
        Swag.require(step == 0 ? left.r > 70 and left.g < 5 : left.r < 5)
        Swag.require(step >= 2 ? left.g > 70 : left.g < 5)
        Swag.require(step < 3 ? right.g > 70 : right.g < 5)
    }

    let delta = expect rig.frame(ref frame, Camera, Width, Height)
    source.extract(ref scene)
    Swag.require(handoff.publish(ref source) and handoff.receive(ref mirror) == 1)
    Swag.require(relay.publish(ref mirror) and relay.receive(ref frame) == 1)
    let full = expect rig.frame(ref frame, Camera, Width, Height)
    Swag.require(full.pixels.toSlice() == delta.pixels.toSlice())
}

// A constant blue irradiance volume around both placements and their atlas islands.
func blueBakedVolume()->BakedLightVolume
{
    var result: #returntype
    with ref result
    {
        .bounds    = {min: {-3, -2, -1}, max: {3, 2, 1}}
        .gridSize  = [1, 1, 1]
        .brickSize = 1
        .atlasSize = [2, 2, 2]
        .indirection.add([0_u8, 0, 0, 1])
        for _ in 8
        {
            .ambient.add([0_u8, 0, 0, 0x78])     // One in the blue channel of packed R11G11B10.
        }

        for ref layer in .coefficients
        {
            layer.resize(32)
            Slice.fill(layer.toSlice(), 128)
        }
    }

    return result
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    scene.images[0] = Pixel.Image.create(1, 1, .RGBA8, [0_u8, 0, 0, 255])
    let folder = CookDirectory.create("prism-baked-shadow-streaming")
    let path   = folder.file("shadow.png")
    let mask   = Pixel.Image.create(1, 1, .RGBA8, [0_u8, 255, 255, 255])
    let bytes  = expect mask.encode(".png")
    expect File.writeAllBytes(path, bytes)
    scene.images.resize(2)
    scene.imageFiles.resize(2)
    scene.imageFiles[1] = {path, size: bytes.count()}
    scene.textures.add({image: 1})
    scene.bakedShadowMaps.add([{texture: 1, lightKeys: [2, 1, 0, 0]}, {texture: 1, lightKeys: [1, 2, 0, 0]}])
    scene.bakedIrradiance[0].shadowMap         = 0
    scene.bakedIrradiance[1].shadowMap         = 1
    scene.reflectionCubes.add(solidCapture(0, 0, 0))
    scene.reflectionCaptures.add({influence: {min: {-2, -2, -2}, max: {2, 2, 2}}})
    rig.renderer.settings.environmentIntensity = 0
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    var world: RenderWorld
    world.extract(ref scene)
    discard world.addLight({kind: .Directional, color: {1, 0, 0}, intensity: 4, bakedShadowKey: 1}, Matrix4x4.createIdentity())
    discard world.addLight({kind: .Directional, color: {0, 1, 0}, intensity: 4, bakedShadowKey: 2}, Matrix4x4.createIdentity())
    let target = expect rig.gpu.createTarget({width: Width, height: Height})
    defer rig.gpu.destroyTarget(target)
    drawViewUntil(rig.renderer, ref world, Camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1)

    for visibility in [false, true]
    {
        rig.renderer.settings.visibilityBuffer = visibility
        let image = expect rig.frame(ref world, Camera, Width, Height)
        checkAtlas(ref image)
    }

    rig.renderer.setImageStreamingActive(1, false)
    rig.renderer.setReflectionCaptureMemoryBudget(0)
    let absent = expect rig.frame(ref world, Camera, Width, Height)
    let left   = absent.pixelColor(18, 20)
    let right  = absent.pixelColor(46, 20)
    Swag.require(left.r > 70 and left.g > 70 and right.r > 70 and right.g > 70)
    Swag.require(not rig.renderer.reflectionCaptureTable.buffer.descriptor.isValid())

    rig.renderer.setImageStreamingActive(1, true)
    rig.renderer.setReflectionCaptureMemoryBudget(24)
    drawViewUntil(rig.renderer, ref world, Camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool
    {
        return renderer.imageStreamingStats().drawable == 1 and renderer.reflectionCaptureTable.bytes == 24
    })
    let restored = expect rig.frame(ref world, Camera, Width, Height)
    checkAtlas(ref restored)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    rig.renderer.settings.environmentIntensity = 0
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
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
    var scene  = paintedPlacements()
    scene.bakedLightVolume = blueBakedVolume()
    let path   = folder.file("atlas.png")
    let bytes  = expect scene.images[0].encode(".png")
    expect File.writeAllBytes(path, bytes)
    scene.images[0] = {}
    scene.imageFiles.add({path: path, size: bytes.count()})
    rig.renderer.settings.environmentIntensity = 0
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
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
    let left   = absent.pixelColor(18, 20)
    let right  = absent.pixelColor(46, 20)
    Swag.require(left.r < 5 and right.g < 5 and left.b > 40 and right.b > 40)
    Swag.require(rig.renderer.imageStreamingStats().resident == 0)

    rig.renderer.setImageStreamingActive(0, true)
    drawViewUntil(rig.renderer, ref world, Camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1)
    let restored = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(restored.pixels.toSlice() == image.pixels.toSlice())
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
    material.metallic  = 1
    material.roughness = 0
    material.setTexture(.Reflection, {texture: 0})
    rig.renderer.settings.environmentIntensity = 0

    let primitive = ref scene.meshes[0].primitives[0]
    for _ in primitive.positions.count
    {
        primitive.colors.add({1, 0.04, 1, 0})
    }

    var world: RenderWorld
    world.extract(ref scene)
    material.vertexColorChannels = .Alpha
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    let reflected = expect rig.frame(ref world, Camera, Width, Height)
    let green     = reflected.pixelColor(18, 20)
    Swag.require(green.g > 70 and green.r < 5 and green.b < 5)

    material.vertexColorChannels = .Rgb
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    let painted = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(cast(u32, painted.pixelColor(18, 20).g) + 25 < green.g)

    material.reflectionStrength = 0
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    let dark = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(dark.pixelColor(18, 20).g < 5)
}

struct AtlasTracePush
{
    scene: Shading.TraceScene
    image: u32
}

#[Swag.Shader.Compute(2)]
func traceAtlas(push: AtlasTracePush)
{
    using Shading
    let index            = Swag.Shader.globalInvocationId().x
    let origin:    F32x3 = [cast(f32, index) * 1.6 - 0.8, 0.12, 1]
    let direction: F32x3 = [0, 0, -1]
    var tracer           = Tracer!{TraceMode.None}{scene: push.scene}
    let hit              = tracer.closest(origin, direction, 2)
    var result:    F32x4
    if hit.isFound()
    {
        let surface = push.scene.surface!{SurfaceParts.None}(hit, direction, 0.01)
        result = withAlpha(push.scene.indirectLight(ref surface, -direction, 0), surface.irradiance.w)
    }

    Swag.Shader.store(imageAt!{.Rgba16F}(push.image), [cast(s32, index), 0], result)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    scene.nodes[1].bakedIrradiance = NoBakedIrradiance
    scene.bakedLightVolume = blueBakedVolume()

    rig.renderer.settings.environmentIntensity      = 0
    rig.renderer.settings.screenSpace.enabled       = true
    rig.renderer.settings.tracedReflections.enabled = true
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    Swag.require(rig.renderer.bakedLightVolume.bytes == 228)
    var world: RenderWorld
    world.extract(ref scene)
    let image = expect rig.frame(ref world, Camera, Width, Height)
    let left  = image.pixelColor(18, 20)
    let right = image.pixelColor(46, 20)
    Swag.require(left.r > 70 and left.b < 5 and right.b > 40 and right.r < 5)

    var trial: StageTrial
    trial.device = rig.device
    trial.addImage(2, 1, .Rgba16Float)
    trial.run!{AtlasTracePush}({compute: Swag.shaderOf(traceAtlas)}, {scene: rig.renderer.rayScene.tables()}, func(push: *AtlasTracePush, tables: [..] const u32)
    {
        push.image = tables[0]
    })
    let colors = cast([*] const Vector4, trial.results[0].storage())
    Swag.require(colors[0].x > 0.3 and colors[0].z < 0.01 and colors[0].w == 1)
    Swag.require(colors[1].z > 0.15 and colors[1].x < 0.01 and colors[1].w == 1)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    rig.renderer.settings.environmentIntensity      = 0
    rig.renderer.settings.screenSpace.enabled       = true
    rig.renderer.settings.tracedReflections.enabled = true
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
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
        let color  = colors[pixel]
        let bright = pixel == 0 ? color.x : color.y
        let dark   = pixel == 0 ? color.y : color.x
        Swag.require(bright > 0.3 and dark < 0.01 and color.w == 1, Format.toString("Ray % returned %", pixel, color))
    }
}

func solidCapture(r, g, b: u8)->ReflectionCube
{
    var result = ReflectionCube{size: 1, format: .Rgba8}
    for _ in 6
    {
        result.pixels.add([r, g, b, 255])
    }

    return result
}

// A denied cube leaves its placements on the ambient fallback. Other captures stay in use,
// including when multiple placements refer to the denied cube.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene: Scene
    scene.reflectionCubes.add(solidCapture(255, 0, 0))
    scene.reflectionCubes.add(solidCapture(0, 255, 0))
    let box = Bounds{min: {-2, -2, -2}, max: {2, 2, 2}}
    scene.reflectionCaptures.add([{cube: 0, influence: box}, {cube: 1, influence: box}, {cube: 0, influence: box}])

    device.textureDenials = 1
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    let table = ref renderer.reflectionCaptureTable
    Swag.require(not table.cubes[0].texture.isValid() and table.cubes[1].entry.isValid())
    Swag.require(table.bytes == 24 and table.buffer.descriptor.isValid())
    let rows = cast([*] const Vector4, device.contents[table.buffer.buffer.id - 1].toSlice().buffer)
    Swag.require(cast #bit(u32, rows[3].y) == 1, "the table references placements of a cube that failed to upload")

    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    Swag.require(table.cubes[0].entry.isValid() and table.cubes[1].entry.isValid() and table.bytes == 48)
    let restored = cast([*] const Vector4, device.contents[table.buffer.buffer.id - 1].toSlice().buffer)
    Swag.require(cast #bit(u32, restored[3].y) == 3)

    var refusedTable: ReflectionCaptureTable
    defer refusedTable.release(gpu)
    device.bufferBudgetDenial = true
    device.bufferQuota = 0
    expect refusedTable.upload(ref renderer, ref scene)
    Swag.require(not refusedTable.buffer.descriptor.isValid() and refusedTable.cubes.isEmpty() and refusedTable.bytes == 0)
    device.bufferQuota = Swag.U32.Max

    var thumbnail = expect Renderer.create(gpu, {mode: .Thumbnail, cook: {enabled: false}})
    device.textureDenials = 1
    requireError(try thumbnail.upload(ref scene), GpuMemoryBudgetError)
    Swag.require(not thumbnail.reflectionCaptureTable.buffer.descriptor.isValid())
}

func twoColorCapture(size: u32)->ReflectionCube
{
    var result = ReflectionCube{size, format: .Rgba8}
    for face in 6
    {
        let color: [4] u8 = face == 0 ? [255, 0, 0, 255] : [0, 0, 255, 255]
        for _ in size * size
        {
            result.pixels.add(color)
        }
    }

    return result
}

// A smaller budget keeps the first shared cube. Pressure retires the table without another
// allocation, and later streaming steps restore the retained data one cube at a time.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene: Scene
    scene.reflectionCubes.add(solidCapture(255, 0, 0))
    scene.reflectionCubes.add(solidCapture(0, 255, 0))
    let box = Bounds{min: {-2, -2, -2}, max: {2, 2, 2}}
    scene.reflectionCaptures.add([{cube: 0, influence: box}, {cube: 1, influence: box}, {cube: 0, influence: box}])
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    scene.reflectionCubes.clear()
    scene.reflectionCaptures.clear()
    let table = ref renderer.reflectionCaptureTable
    let red   = table.cubes[0].texture.id
    let base  = renderer.uploadedTextureBytes - table.bytes

    renderer.setReflectionCaptureMemoryBudget(24)
    Swag.require(not renderer.isStreamingSettled())
    discard expect renderer.serviceStreaming()
    Swag.require(table.bytes == 24 and renderer.uploadedTextureBytes == base + 24)
    Swag.require(table.cubes[0].texture.id == red and not table.cubes[1].entry.isValid())
    let rows = cast([*] const Vector4, device.contents[table.buffer.buffer.id - 1].toSlice().buffer)
    Swag.require(cast #bit(u32, rows[3].y) == 2, "both placements of the retained cube should remain published")

    let published = table.buffer.descriptor.index
    device.bufferQuota = 0
    device.bufferBudgetDenial = true
    renderer.setReflectionCaptureMemoryBudget(48)
    discard expect renderer.serviceStreaming()
    Swag.require(table.bytes == 24 and table.buffer.descriptor.index == published and table.cubes[0].texture.id == red,
                 "a refused replacement table discarded usable captures within the budget")

    renderer.streamTrim = .Images
    expect renderer.publishStreaming(ref renderer.frameProfiler, false)
    Swag.require(table.bytes == 0 and not table.buffer.descriptor.isValid() and renderer.uploadedTextureBytes == base)
    device.bufferQuota = Swag.U32.Max

    renderer.streamTrim = .None
    renderer.setReflectionCaptureMemoryBudget(48)
    device.textureDenials = 1
    discard expect renderer.serviceStreaming()
    Swag.require(table.bytes == 0 and renderer.reflectionCaptureSources.pending)
    discard expect renderer.serviceStreaming()
    Swag.require(table.bytes == 24 and not table.cubes[0].entry.isValid() and table.cubes[1].entry.isValid(), "a refused cube starved another delivery")

    renderer.setReflectionCaptureMemoryBudget(48)
    discard expect renderer.serviceStreaming()
    Swag.require(table.bytes == 48 and renderer.uploadedTextureBytes == base + 48 and not renderer.reflectionCaptureSources.pending)
    Swag.require(table.cubes[0].entry.isValid() and table.cubes[1].entry.isValid())

    renderer.setReflectionCaptureMemoryBudget(0)
    discard expect renderer.serviceStreaming()
    Swag.require(table.bytes == 0 and not table.buffer.descriptor.isValid() and renderer.uploadedTextureBytes == base)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    scene.bakedIrradiance.clear()
    scene.nodes[0].bakedIrradiance = NoBakedIrradiance
    scene.nodes[1].bakedIrradiance = NoBakedIrradiance
    scene.materials[0].metallic    = 1
    scene.materials[0].roughness   = 0
    scene.reflectionCubes.add(solidCapture(255, 0, 0))
    scene.reflectionCubes.add(solidCapture(0, 255, 0))

    // More than four placements make the lookup descend the hierarchy. Every placement still
    // shares one of only two cubemaps.
    for i in 12_u32
    {
        let x = cast(f32, i) * 1.6 - 0.8
        scene.reflectionCaptures.add({cube: i & 1, origin: {x, 0, 0}, fadeDistance: 0.3,
                                      influence: {min: {x - 0.95, -2, -2}, max: {x + 0.95, 2, 2}}})
    }

    rig.renderer.settings.environmentIntensity = 0
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    Swag.require(rig.renderer.reflectionCaptureTable.bytes == 48)
    var world: RenderWorld
    world.extract(ref scene)
    let image = expect rig.frame(ref world, Camera, Width, Height)
    checkAtlas(ref image)

    rig.renderer.setReflectionCaptureMemoryBudget(24)
    discard expect rig.renderer.serviceStreaming()
    let evicted = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(evicted.pixelColor(18, 20).r > 70 and evicted.pixelColor(46, 20).g < 5)

    rig.renderer.setReflectionCaptureMemoryBudget(48)
    discard expect rig.renderer.serviceStreaming()
    let restored = expect rig.frame(ref world, Camera, Width, Height)
    checkAtlas(ref restored)
}

struct CaptureLookupPush
{
    table: u32
    image: u32
}

#[Swag.Shader.Compute(4)]
func lookupCapture(push: CaptureLookupPush)
{
    using Shading
    let index           = Swag.Shader.globalInvocationId().x
    let points: [4] f32 = [-0.75, 0, 0.75, 2]
    let at:     F32x3   = [points[index], 0, 0]
    let value           = localReflection(push.table, at, [0, 0, 1], 0)
    Swag.Shader.store(imageAt!{.Rgba16F}(push.image), [cast(s32, index), 0], value)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    scene.reflectionCubes.add(twoColorCapture(4))
    scene.reflectionCubes.add(solidCapture(0, 255, 0))
    scene.reflectionCaptures.add({cube: 0, origin: {-1.9, 0, 0}, fadeDistance: 0.4,
                                  influence: {min: {-1, -1, -0.5}, max: {0.2, 1, 0.5}}})
    scene.reflectionCaptures.add({cube: 1, origin: {0.85, 0, 0}, fadeDistance: 0.4,
                                  influence: {min: {-0.2, -1, -1}, max: {1.8, 1, 1}}})
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)

    var trial: StageTrial
    trial.device = rig.device
    trial.addImage(4, 1, .Rgba16Float)
    let table = rig.renderer.reflectionCaptureTable.buffer.descriptor.index
    trial.run!{CaptureLookupPush}({compute: Swag.shaderOf(lookupCapture)}, {table: table}, func(push: *CaptureLookupPush, tables: [..] const u32)
    {
        push.image = tables[0]
    })
    let colors = cast([*] const Vector4, trial.results[0].storage())
    Swag.require(colors[0].x > 0.9 and colors[0].z < 0.1, Format.toString("the box projected the forward ray onto % instead of the red face", colors[0]))
    Swag.require(colors[1].x > 0.35 and colors[1].y > 0.45 and colors[1].w == 1, Format.toString("the overlapping captures blended to %", colors[1]))
    Swag.require(colors[2] == Vector4{0, 1, 0, 1} and colors[3] == Vector4{})
}

#[Swag.Shader.Compute(4)]
func lookupSphereCapture(push: CaptureLookupPush)
{
    using Shading
    let index       = Swag.Shader.globalInvocationId().x
    let xs: [4] f32 = [2, 2.75, 2.8, 1.25]
    let ys: [4] f32 = [0, 0, 0.8, 0]
    let value       = localReflection(push.table, [xs[index], ys[index], 0], [0, 0, 1], 0)
    Swag.Shader.store(imageAt!{.Rgba16F}(push.image), [cast(s32, index), 0], value)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    scene.reflectionCubes.add(twoColorCapture(16))
    scene.reflectionCubes.add(solidCapture(0, 255, 0))
    scene.reflectionCaptures.add({cube: 0, origin: {2.15, 0, 0.25}, fadeDistance: 0.5,
                                  sphere: {center: {2, 0, 0}, radius: 1}})
    scene.reflectionCaptures.add({cube: 1, fadeDistance: 0,
                                  influence: {min: {1, -1, -1}, max: {1.5, 1, 1}}})
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)

    var trial: StageTrial
    trial.device = rig.device
    trial.addImage(4, 1, .Rgba16Float)
    let table = rig.renderer.reflectionCaptureTable.buffer.descriptor.index
    trial.run!{CaptureLookupPush}({compute: Swag.shaderOf(lookupSphereCapture)}, {table: table}, func(push: *CaptureLookupPush, tables: [..] const u32)
    {
        push.image = tables[0]
    })
    let colors = cast([*] const Vector4, trial.results[0].storage())
    Swag.require(colors[0] == Vector4{0, 0, 1, 1})

    // At this point the sphere exits through the red face. An enclosing box would read blue.
    Swag.require(colors[1].x > 0.99 and colors[1].z < 0.01 and colors[1].w == 0.5,
                 Format.toString("the sphere projected the forward ray onto %", colors[1]))
    Swag.require(colors[2] == Vector4{}, "an enclosing-box corner must fall outside the sphere")
    Swag.require(Math.abs(colors[3].y - 2.0 / 3) < 0.002 and
                 Math.abs(colors[3].z - 1.0 / 3) < 0.002 and
                 colors[3].w == 1,
                 Format.toString("the sphere and the box blended to %", colors[3]))
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, [0_u8, 0, 255, 255]))
    scene.textures.add({image: 1, sampler: 0})
    for ref binding in scene.bakedIrradiance
    {
        binding.direction = {texture: 1, scale: {0, 0, 2, 0}, offset: {0, 0, -1, 0}}
    }

    scene.nodes[1].rotation = Quaternion.fromAxisAngle({0, 1, 0}, Angle.fromDegrees(65).radians)
    rig.renderer.settings.environmentIntensity      = 0
    rig.renderer.settings.screenSpace.enabled       = true
    rig.renderer.settings.tracedReflections.enabled = true
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    var world: RenderWorld
    world.extract(ref scene)
    let image = expect rig.frame(ref world, Camera, Width, Height)
    let red   = image.pixelColor(18, 20).r
    let green = image.pixelColor(46, 20).g
    Swag.require(green > 35 and cast(u32, green) + 22 < red)

    var trial: StageTrial
    trial.device = rig.device
    trial.addImage(2, 1, .Rgba16Float)
    trial.run!{AtlasTracePush}({compute: Swag.shaderOf(traceAtlas)}, {scene: rig.renderer.rayScene.tables()}, func(push: *AtlasTracePush, tables: [..] const u32)
    {
        push.image = tables[0]
    }, [1, 1, 1])
    let colors = cast([*] const Vector4, trial.results[0].storage())
    Swag.require(colors[0].x > 0.35 and colors[1].y > 0.13 and colors[1].y < 0.21, Format.toString("the traced response of the two normals was % and %", colors[0], colors[1]))

    // The diffuse atlas is already resident when the independent coefficient map streams in.
    let folder = CookDirectory.create("prism-directional-lightmap-streaming")
    let path   = folder.file("direction.png")
    let bytes  = expect scene.images[1].encode(".png")
    expect File.writeAllBytes(path, bytes)
    scene.images[1] = {}
    scene.imageFiles.resize(2)
    scene.imageFiles[1] = {path: path, size: bytes.count()}
    rig.renderer.settings.screenSpace.enabled       = false
    rig.renderer.settings.tracedReflections.enabled = false
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)
    let target = expect rig.gpu.createTarget({width: Width, height: Height})
    defer rig.gpu.destroyTarget(target)
    drawViewUntil(rig.renderer, ref world, Camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1)
    let streamed = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(Math.abs(cast(s32, streamed.pixelColor(46, 20).g) - green) <= 1)
    rig.renderer.setImageStreamingActive(1, false)
    let undirected = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(undirected.pixelColor(46, 20).g > cast(u32, green) + 22)
    Swag.require(rig.renderer.imageStreamingStats().resident == 0)

    rig.renderer.setImageStreamingActive(1, true)
    drawViewUntil(rig.renderer, ref world, Camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().drawable == 1)
    let restored = expect rig.frame(ref world, Camera, Width, Height)
    Swag.require(restored.pixels.toSlice() == streamed.pixels.toSlice())
}

// The second strongest capture changes across zero. Both outer colors must remain continuous,
// and a set of unit-channel cubes must keep its full combined reflection at the handoff.
#[Swag.Shader.Compute(4)]
func lookupCaptureHandoff(push: CaptureLookupPush)
{
    using Shading
    let index = Swag.Shader.globalInvocationId().x
    let points: [4] f32 = [-0.002, 0, 0.002, -2]
    let value = localReflection(push.table, [points[index], 0, 0], [0, 0, 1], 0.4)
    Swag.Shader.store(imageAt!{.Rgba16F}(push.image), [cast(s32, index), 0], value)
}

#test
{
    var rig = expect GoldenRig.open(checked: true)
    defer rig.close()
    var scene = paintedPlacements()
    scene.reflectionCubes.add(solidCapture(255, 0, 0))
    scene.reflectionCubes.add(solidCapture(0, 255, 0))
    scene.reflectionCubes.add(solidCapture(0, 0, 255))
    scene.reflectionCaptures.add({cube: 0, fadeDistance: 1, influence: {min: {-3, -2, -2}, max: {3, 2, 2}}})
    scene.reflectionCaptures.add({cube: 1, fadeDistance: 1, influence: {min: {-1, -2, -2}, max: {0.5, 2, 2}}})
    scene.reflectionCaptures.add({cube: 2, fadeDistance: 1, influence: {min: {-0.5, -2, -2}, max: {1, 2, 2}}})
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(ref rig.renderer)

    var trial: StageTrial
    trial.device = rig.device
    trial.addImage(4, 1, .Rgba16Float)
    let table = rig.renderer.reflectionCaptureTable.buffer.descriptor.index
    trial.run!{CaptureLookupPush}({compute: Swag.shaderOf(lookupCaptureHandoff)}, {table: table}, func(push: *CaptureLookupPush, tables: [..] const u32)
    {
        push.image = tables[0]
    })

    let colors = cast([*] const Vector4, trial.results[0].storage())
    for i in 3
    {
        let color = colors[i]
        Swag.require(color.x > 0.49 and color.y > 0.24 and color.z > 0.24, "a capture drops out during the handoff")
        Swag.require(Math.abs(color.x + color.y + color.z - 1) < 0.002 and color.w == 1)
    }

    Swag.require(Math.abs(colors[0].y - colors[2].y) < 0.005 and Math.abs(colors[0].z - colors[2].z) < 0.005)
    Swag.require(colors[3] == Vector4{1, 0, 0, 1})
}
