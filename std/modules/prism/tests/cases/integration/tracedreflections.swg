#global private

using Core, Core.Math

// A full-rate reflection frame can run on a device whose storage descriptor range
// fits the compact indices but would reject the same number of 16-byte ray records.
#[Swag.TestTag("integration.renderer.vulkan.reflectionrange")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    const Limit = 1024_u64 * 1024
    let previousLimit = gpu.features().maxStorageBufferBytes
    Gpu.Diagnostics.setStorageBufferLimit(device, Math.min(previousLimit, Limit))
    defer Gpu.Diagnostics.setStorageBufferLimit(device, previousLimit)

    var scene = screenCube()
    scene.materials[0].roughness = 0.1
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.reflections.enabled = false
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.globalIllumination.enabled = false
    renderer.settings.autoExposure.enabled = false
    renderer.settings.solarSky.enabled = false
    renderer.settings.tracedReflections = {enabled: true, resolution: .Full}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    const Width  = 512_u32
    const Height = 256_u32
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, target)
    Swag.require(image.width == Width and image.height == Height)

    var traced = false
    for pass in renderer.graph.passes where pass.live and pass.name == "traced reflection trace"
    {
        traced = true
    }

    Swag.require(traced and device.stats().stateMismatches == 0)
}

// Reads the same vertex table while growing it across two descriptor boundaries.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().storageTextures or not RayScene.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    const Stage = #run testStage("readRows", """
        struct RowPush
        {
            scene:  TraceScene
            tables: U32x4
            params: U32x4
        }

        #[Swag.Shader.Compute(4)]
        func readRows(push: RowPush)
        {
            const Rows: [2] [4] u32 = [[0, 3, 7, 14], [15, 16, 31, 34]]
            let lane = Swag.Shader.localInvocationId().x
            Swag.Shader.store(imageAt!{.Rgba32F}(push.tables.x), [cast(s32, lane), 0], push.scene.vertexRow(Rows[push.tables.y][lane]))
        }

        """, files: [SwagScreenSpace, RayScene.SwagRays])
    // The ranges below are short, whatever the device can name.
    const RangeBytes = 256_u64
    let stage        = RayVertexStorage.stageOf(Stage, RangeBytes)
    let pipeline     = expect gpu.createComputePipeline({shaders: {compute: stage.toString(), name: "test.tracedreflections"},
                                                     pushConstantBytes: cast(u32, #sizeof(TestTracePush))})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 4, height: 1, format: .Rgba32Float, storage: true}, [])
    defer gpu.destroyTexture(output)
    let destination = expect gpu.createStorageTextureDescriptor(output, 0)
    defer gpu.destroyDescriptor(destination)

    func checkReads(gpu: Prism.IDevice, pipeline: PipelineHandle, output: TextureHandle, destination: Descriptor, vertices: *const RayVertexStorage, indices: [4] u32, values: [..] const Vector4, upper = false)
    {
        var constants: TestTracePush
        constants.scene.geometry.y = vertices.binding()
        constants.scene.lights.w = vertices.pageShift
        constants.tables.x  = destination.index
        constants.tables.y  = cast(u32, upper)

        var commands: CommandList
        commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ShaderWrite))
        commands.setPipeline(pipeline)
        commands.setPushConstants(constants)
        commands.dispatch(1)
        commands.barrier(Barrier.ofTexture(output, .ShaderWrite, .ShaderRead))
        discard expect submitList(gpu, ref commands)

        let result = expect Prism.readTexture(gpu, {output})
        for index, pixel in indices
        {
            requireTexel(result, cast(s32, pixel), 0, values[index])
        }
    }

    var values: [35] Vector4
    for ref value, index in values
    {
        let number = cast(f32, index)
        deref value = {number, -number, 0.25, 1}
    }

    var vertices: RayVertexStorage
    defer vertices.release(gpu)
    expect vertices.write(gpu, values[0 until 15], RangeBytes)
    Swag.require(vertices.pageShift == 0)
    checkReads(gpu, pipeline, output, destination, ref vertices, [0, 3, 7, 14], values)

    device.setTransferCapture(true)
    expect vertices.write(gpu, values, RangeBytes, kept: 15, growing: true)
    device.setTransferCapture(false)
    device.sealStreamBatch()
    device.drainStreamTransfers()
    Swag.require(vertices.pageShift == 4 and vertices.descriptors.count == 3)
    checkReads(gpu, pipeline, output, destination, ref vertices, [0, 3, 7, 14], values)
    checkReads(gpu, pipeline, output, destination, ref vertices, [15, 16, 31, 34], values, upper: true)

    values[34] = {23, 24, 25, 1}
    expect vertices.write(gpu, values, RangeBytes, kept: 32, growing: true)
    checkReads(gpu, pipeline, output, destination, ref vertices, [15, 16, 31, 34], values, upper: true)
    Swag.require(device.stats().stateMismatches == 0)
}

// Adds a mesh of one axis-aligned box from `low` to `high`, with flat normals, with material
// `material`, and a node placing it.
func addTracedBox(scene: *Prism.Scene, low, high: Vector3, material: u32)
{
    var primitive: Prism.Primitive
    let normals:   [6] Vector3 = [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}]
    for normal in normals
    {
        // Two axes across the face, ordered so that their cross product is the normal.
        var u = Vector3{normal.y + normal.z, 0, normal.x}
        if normal.y != 0
        {
            u = {0, 0, normal.y}
        }

        let v      = normal.cross(u)
        let center = (low + high) * 0.5
        let half   = (high - low) * 0.5
        let first  = cast(u32, primitive.positions.count)
        for corner in 4
        {
            let su: f32 = (corner == 1 or corner == 2) ? 1 : -1
            let sv: f32 = corner >= 2 ? 1 : -1
            let p       = normal + u * su + v * sv
            primitive.positions.add(center + Vector3{p.x * half.x, p.y * half.y, p.z * half.z})
            primitive.normals.add(normal)
        }

        let indices: [6] u32 = [first, first + 1, first + 2, first, first + 2, first + 3]
        primitive.indices.add(indices)
    }

    primitive.material = material
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: cast(u32, scene.meshes.count - 1)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Returns the pixel of a `width` by `height` image where `camera` sees `point`, from its top left.
internal func tracedPixelOf(camera: Prism.OrbitCamera, point: Vector3, width, height: u32)->struct {x: s32, y: s32}
{
    let m = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, width) / height))
    let p = [point.x, point.y, point.z, 1_f32]
    var clip: [4] f32
    for j in 4
    {
        for i in 4
        {
            clip[j] += p[i] * m.m[i, j]
        }
    }

    return {cast(s32, (clip[0] / clip[3] * 0.5 + 0.5) * width), cast(s32, (0.5 - clip[1] / clip[3] * 0.5) * height)}
}

// Returns the mean color of the five by five pixels around `at`, from 0 to 255.
internal func tracedMeanColor(image: Pixel.Image, at: struct {x: s32, y: s32})->Vector3
{
    var total: Vector3
    for dy in 5
    {
        for dx in 5
        {
            let color = image.pixelColor(at.x + cast(s32, dx) - 2, at.y + cast(s32, dy) - 2)
            total += Vector3{cast(f32, color.r), cast(f32, color.g), cast(f32, color.b)}
        }
    }

    return total / 25
}

// A glossy floor and, above the top of the image, a red emissive slab that only its reflection
// shows; the camera looks down at the floor.
internal func glossyFloorScene()->Prism.Scene
{
    var result: #returntype
    result.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.2})
    result.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0, 0}, emissiveStrength: 1.5})
    addTracedBox(ref result, {-6, -0.2, -6}, {6, 0, 6}, 0)
    addTracedBox(ref result, {-1, 2.4, -4}, {1, 3.6, -2.5}, 1)
    return result
}

internal func glossyFloorCamera()->Prism.OrbitCamera
{
    var result: #returntype
    result.target      = {0, 0, 0.5}
    result.distance    = 4
    result.pitch       = Angle.fromDegrees(45)
    result.sceneRadius = 8
    return result
}

// A depth-walk hit on a bright bar's silhouette must stay within the reflected
// ray's footprint. Otherwise the tolerance for solid surfaces lengthens the bar.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, roughness: 1, emissive: {0, 0.12, 0.45}})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, roughness: 1, emissive: {0.9, 0, 0}})
    addTracedBox(ref scene, {-4, -0.1, -3}, {4, 0, 5}, 0)
    addTracedBox(ref scene, {-4, 0, -2.10}, {4, 3.6, -2.04}, 1)
    addTracedBox(ref scene, {-0.11, 0.83, -1.35}, {0.11, 2.13, -1.32}, 2)

    const Width  = 256_u32
    const Height = 144_u32
    let camera = OrbitCamera{target: {0, 0.55, -0.65}, distance: 5.2, pitch: Angle.fromDegrees(27),
                             sceneRadius: 9, nearClip: 0.05, verticalFov: Angle.fromDegrees(51)}
    let beyond = tracedPixelOf(camera, {0, -0.55, -1.32}, Width, Height)
    let inside = tracedPixelOf(camera, {0, -1.25, -1.32}, Width, Height)
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    for mode in [false, true]
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                    brdfTableSize: 8, brdfTableSamples: 4})
        renderer.settings = cpuRenderSettings()
        renderer.settings.exposure.scale                = 1
        renderer.settings.screenSpace.enabled           = true
        renderer.settings.screenSpace.reflections       = {enabled: mode, resolution: .Full}
        renderer.settings.tracedReflections              = {enabled: true, resolution: .Full, maxRoughness: 0.17, samples: 1}
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        for _ in 8
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let image = expect Prism.readTarget(gpu, target)
        let outsideColor = tracedMeanColor(image, beyond)
        let insideColor  = tracedMeanColor(image, inside)
        Swag.require(insideColor.x > 130 and insideColor.x > insideColor.z, "the bar is visible in the reflection")
        Swag.require(outsideColor.x < 22 and outsideColor.z > 65,
                     Format.toString("the reflection extends past the bar: %", outsideColor.x))
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// Renders `frames` frames of `scene` with the screen-space lighting, and the traced reflections
// when `traced`, and returns the image of the last.
func renderGlossyFloor(gpu: Prism.IDevice, scene: *Prism.Scene, traced: bool, frames: u32)->Pixel.Image
{
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = traced
    renderer.settings.environmentIntensity      = 0.1
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    for _ in frames
    {
        expect renderer.render(ref world, glossyFloorCamera(), target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// A pan moves a narrow polished strip through the phases of the half-resolution trace.
// The same ceiling fills its lobe throughout. Adjacent untraced pixels must not count
// as misses and dilute the reflection as the sampling grid crosses the strip.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.29})
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.42})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0, 0}, emissiveStrength: 1})
    addTracedBox(ref scene, {-0.05, -0.2, -6}, {0.05, 0, 6}, 0)
    addTracedBox(ref scene, {-6, -0.2, -6}, {-0.05, 0, 6}, 1)
    addTracedBox(ref scene, {0.05, -0.2, -6}, {6, 0, 6}, 1)
    addTracedBox(ref scene, {-20, 3.5, -20}, {20, 4, 20}, 2)

    var high: Prism.RenderSettings
    high.setQuality(.High)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled  = true
    renderer.settings.tracedReflections    = high.tracedReflections
    renderer.settings.environmentIntensity = 0
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 128, height: 96})
    defer gpu.destroyTarget(target)

    var camera  = glossyFloorCamera()
    let eye     = camera.position()
    let point   = camera.target
    var lowRed  = 255
    var highRed = 0
    for frame in 24
    {
        camera.yaw    = Angle.fromDegrees(cast(f32, frame) * 0.35)
        camera.target = eye - camera.axes().back * camera.distance
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let image = expect Prism.readTarget(gpu, target)
        let at    = tracedPixelOf(camera, point, 128, 96)
        let red   = cast(s32, image.pixelColor(at.x, at.y).r)
        lowRed  = Math.min(lowRed, red)
        highRed = Math.max(highRed, red)
    }

    Console.printf("traced strip during rotation: red % to %\n", lowRed, highRed)
    Swag.require(lowRed > 200 and highRed - lowRed < 15, "untraced neighbors preserve the polished strip during rotation")
}

// Thin off-screen emitters give a dark glossy floor a noisy incident signal.
// Track the same floor points through a turn and then an advance along the
// emitters. The half-resolution grid moves across them in both cases.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.29})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0, 0}, emissiveStrength: 0.2})
    addTracedBox(ref scene, {-6, -0.2, -6}, {6, 0, 6}, 0)
    for i in 41
    {
        let x = (cast(f32, i) - 20) * 0.3
        addTracedBox(ref scene, {x, 3.5, -12}, {x + 0.03, 3.51, 6}, 1)
    }

    var high: Prism.RenderSettings
    high.setQuality(.High)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled  = true
    renderer.settings.screenSpace.temporal = high.screenSpace.temporal
    renderer.settings.tracedReflections    = high.tracedReflections
    renderer.settings.environmentIntensity = 0
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 160, height: 128})
    defer gpu.destroyTarget(target)

    var camera = glossyFloorCamera()
    let eye    = camera.position()
    for _ in 64
    {
        expect renderer.render(ref world, camera, target, {})
    }

    var previous: [9] f32
    const TurnFrames    = 40
    const AdvanceFrames = 24
    var turn, advance, turnLight, advanceLight: f32
    for frame in TurnFrames + AdvanceFrames + 1
    {
        if frame <= TurnFrames
        {
            camera.yaw    = Angle.fromDegrees(cast(f32, frame) * 0.45)
            camera.target = eye - camera.axes().back * camera.distance
        }
        else
        {
            camera.target.z -= 0.035
        }

        expect renderer.render(ref world, camera, target, {})
        let image = expect Prism.readTarget(gpu, target)
        for i in 9
        {
            let point = Vector3{(cast(f32, i) - 4) * 0.25, 0, 0.5}
            let at    = tracedPixelOf(camera, point, 160, 128)

            // Average a small patch so that crossing a pixel boundary does
            // not measure the display dither as a lighting change.
            let red = tracedMeanColor(image, at).x
            if frame > TurnFrames
            {
                advance      += Math.abs(red - previous[i])
                advanceLight += red
            }
            else
            {
                turnLight += red
                if frame != 0
                {
                    turn += Math.abs(red - previous[i])
                }
            }

            previous[i] = red
        }
    }

    turn         /= TurnFrames * 9
    turnLight    /= (TurnFrames + 1) * 9
    advance      /= AdvanceFrames * 9
    advanceLight /= AdvanceFrames * 9
    Console.printf("glossy floor during rotation: red %, mean change %\n", turnLight, turn)
    Console.printf("glossy floor during advance: red %, mean change %\n", advanceLight, advance)
    Swag.require(turnLight > 40 and turn < 0.4, "a pure turn keeps a noisy reflection stable without losing its light")
    Swag.require(advanceLight > 40 and advance < 0.68, "a broad reflection stays stable as the eye advances")
}

// The reflection moves across the floor as the eye moves sideways. A
// depth test alone accepts the old light on this same plane.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        return
    }

    var scene = glossyFloorScene()
    scene.materials[0].roughness = 0.3
    var high: Prism.RenderSettings
    high.setQuality(.High)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled  = true
    renderer.settings.screenSpace.temporal = high.screenSpace.temporal
    renderer.settings.tracedReflections    = high.tracedReflections
    renderer.settings.environmentIntensity = 0
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    const Width  = 256
    const Height = 160
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    var camera = glossyFloorCamera()
    camera.target.x = -1
    for _ in 64
    {
        expect renderer.render(ref world, camera, target, {})
    }

    for _ in 32
    {
        camera.target.x += 0.0625
        expect renderer.render(ref world, camera, target, {})
    }

    let moving = expect Prism.readTarget(gpu, target)
    for _ in 80
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let settled = expect Prism.readTarget(gpu, target)
    // The centroid measures lag without penalizing individual noisy rays.
    var movingLight, settledLight, movingMoment, settledMoment: f32
    for y in Height
    {
        for x in Width
        {
            let px = cast(s32, x)
            let py = cast(s32, y)
            let a = cast(f32, moving.pixelColor(px, py).r)
            let b = cast(f32, settled.pixelColor(px, py).r)
            movingLight   += a
            settledLight  += b
            movingMoment  += a * cast(f32, x)
            settledMoment += b * cast(f32, x)
        }
    }

    Swag.require(settledLight > Width * Height * 5 and movingLight > 0.8 * settledLight)
    let lag = Math.abs(movingMoment / movingLight - settledMoment / settledLight)
    Console.printf("glossy floor lateral motion: lag % pixels, light ratio %\n", lag, movingLight / settledLight)
    Swag.require(lag < 3, "the reflected slab trails behind during lateral motion")
}

// A small emitter lights a patch of the floor. A moving gather must
// not dilute that patch with distant samples from the same plane.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().rayQuery or not GlobalIllumination.isSupported(gpu) or not Upscaler.supports(gpu.features())
    {
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.7, 0.7, 0.7, 1}, metallic: 0, roughness: 1})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 1, 1}, emissiveStrength: 4})
    addTracedBox(ref scene, {-4, -0.2, -4}, {4, 0, 4}, 0)
    addTracedBox(ref scene, {-0.16, 0.08, 0.34}, {0.16, 0.4, 0.66}, 1)

    var renderer = expect Prism.Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.dynamic  = false
    renderer.settings.resolution.maxScale = 0.5
    renderer.settings.autoExposure.enabled = false
    renderer.settings.environmentIntensity = 0
    renderer.settings.exposure = {0.05}
    renderer.setRenderScale(0.5)
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    const Width  = 640
    const Height = 360
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    var camera = glossyFloorCamera()
    camera.target.x = -0.4
    for _ in 76
    {
        expect renderer.render(ref world, camera, target, {})
    }

    for _ in 32
    {
        camera.target.x += 0.025
        expect renderer.render(ref world, camera, target, {})
    }

    let moving = expect Prism.readTarget(gpu, target)
    for _ in 80
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let settled = expect Prism.readTarget(gpu, target)
    let at = tracedPixelOf(camera, {0, 0, 0.86}, Width, Height)
    var movingLight, settledLight: f32
    for y in 16
    {
        for x in 32
        {
            let px = at.x + cast(s32, x) - 16
            let py = at.y + cast(s32, y) - 8
            movingLight  += cast(f32, moving.pixelColor(px, py).r)
            settledLight += cast(f32, settled.pixelColor(px, py).r)
        }
    }

    movingLight  /= 32 * 16
    settledLight /= 32 * 16
    Console.printf("gather near emitter: moving %, settled %\n", movingLight, settledLight)
    Swag.require(settledLight > 40 and Math.abs(movingLight - settledLight) < 1.5, "the pool of light changes during travel")
}

// A glossy floor reflects a red emissive slab that the screen does not show: the screen-space
// reflections cannot find it and the environment lights the floor, while the traced reflections
// bring its red light where its reflection is seen, and little of it on the floor away from it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene  = glossyFloorScene()
    let camera = glossyFloorCamera()

    // The slab is above the image; its mirror image, below the floor, is seen near the far edge.
    let top = tracedPixelOf(camera, {0, 2.4, -2.5}, 96, 64)
    Swag.require(top.y < 0, "the slab is not on screen")
    let eye     = camera.position()
    let mirror  = Vector3{0, -3, -3.25}
    let crossed = eye + (mirror - eye) * (eye.y / (eye.y - mirror.y))
    let seen    = tracedPixelOf(camera, crossed, 96, 64)
    let beside  = tracedPixelOf(camera, {2.5, 0, crossed.z}, 96, 64)
    Swag.require(seen.y >= 2 and seen.y < 62, "the mirror image is on screen")

    var reflected, near: [2] Vector3
    for traced in 2
    {
        let image = renderGlossyFloor(gpu, ref scene, traced == 1, 8)
        reflected[traced] = tracedMeanColor(image, seen)
        near[traced]      = tracedMeanColor(image, beside)
    }

    Console.printf("traced reflections: mirror image % % % then % % %, near floor % % % then % % %\n",
                   reflected[0].x,
                   reflected[0].y,
                   reflected[0].z,
                   reflected[1].x,
                   reflected[1].y,
                   reflected[1].z,
                   near[0].x,
                   near[0].y,
                   near[0].z,
                   near[1].x,
                   near[1].y,
                   near[1].z)
    Swag.require(reflected[1].x > reflected[0].x + 40, "the traced reflection brings the slab's light")
    Swag.require(reflected[1].x > reflected[1].y * 2, "the traced reflection is red")
    Swag.require(reflected[0].x < reflected[0].y * 1.5, "the screen-space reflection does not see the slab")
    Swag.require(near[1].x - near[0].x < (reflected[1].x - reflected[0].x) * 0.2, "the floor away from the slab's reflection gets little of its light")

    scene.materials[1].alphaMode = .Blend
    let texel: [4] u8 = [255, 255, 255, 0]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, texel))
    scene.textures.add(Texture{image: 0})
    scene.materials[1].setTexture(.BaseColor, {texture: 0})
    var uv: Array!{Vector2}
    uv.resize(scene.meshes[1].primitives[0].positions.count)
    scene.meshes[1].primitives[0].texCoordSets.add(#move uv)
    let clear = tracedMeanColor(renderGlossyFloor(gpu, ref scene, true, 8), seen)
    Swag.require(clear.x + 40 < reflected[1].x and clear.x < clear.y * 1.5,
                 "traced reflections pass through a blended surface with zero texture alpha")

    let textureAlpha: [8] u8 = [255, 255, 255, 255, 255, 255, 255, 0]
    scene.images[0] = Pixel.Image.create(2, 1, .RGBA8, textureAlpha)
    scene.samplers.add(Sampler{magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    scene.textures[0].sampler = 0
    scene.materials[1].setTexture(.BaseColor, {texture: 0, transform: {offset: {0.75, 0}}})
    let transformed = tracedMeanColor(renderGlossyFloor(gpu, ref scene, true, 8), seen)
    Console.printf("reflected red through transformed alpha: %, clear %, opaque %\n", transformed.x, clear.x, reflected[1].x)
    Swag.require(Math.abs(transformed.x - clear.x) <= 5, "world rays sample alpha at the transformed texture coordinates")

    // UV0 remains opaque. Only the second set addresses the gap.
    let slab = ref scene.meshes[1].primitives[0]
    var second: Array!{Vector2}
    for _ in slab.positions.count
    {
        second.add(Vector2{0.75, 0.5})
    }

    slab.texCoordSets.add(#move second)
    scene.materials[1].alphaMode = .Mask
    scene.materials[1].setTexture(.BaseColor, {texture: 0, texCoord: 1})
    let masked = tracedMeanColor(renderGlossyFloor(gpu, ref scene, true, 8), seen)
    Swag.require(Math.abs(masked.x - clear.x) <= 5, "a masked ray hit uses the base color map's own coordinate set")

    scene.materials[1].setTexture(.BaseColor, {})
    for _ in slab.positions.count
    {
        slab.colors.add(Vector4{1, 1, 1, 0})
    }

    let vertexMask = tracedMeanColor(renderGlossyFloor(gpu, ref scene, true, 8), seen)
    Swag.require(Math.abs(vertexMask.x - clear.x) <= 5, "a masked ray hit respects vertex alpha without a texture")

    let emissionMap: [8] u8 = [255, 255, 255, 255, 0, 0, 0, 255]
    scene.images[0] = Pixel.Image.create(2, 1, .RGBA8, emissionMap)
    scene.materials[1].alphaMode = .Opaque
    scene.materials[1].setTexture(.BaseColor, {})
    scene.materials[1].setTexture(.Emissive, {texture: 0, transform: {offset: {0.75, 0}}})
    let dark = tracedMeanColor(renderGlossyFloor(gpu, ref scene, true, 8), seen)
    Swag.require(dark.x <= clear.x + 5, "the reflected emitter samples its transformed emissive map")
    scene.materials[1].setTexture(.Emissive, {texture: 0, texCoord: 1})
    let secondSet = tracedMeanColor(renderGlossyFloor(gpu, ref scene, true, 8), seen)
    Swag.require(secondSet.x <= clear.x + 5, "the reflected emitter samples its second coordinate set")
}

internal func addReflectionPane(scene: *Scene, height: f32, material: u32)
{
    var pane: Primitive
    let corners: [4] Vector3 = [{-2, height, -0.5}, {2, height, -0.5}, {2, height, -2.2}, {-2, height, -2.2}]
    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    pane.positions.add(corners)
    pane.indices.add(indices)
    for _ in 4
    {
        pane.normals.add({0, 1, 0})
    }

    pane.material = material
    var mesh: Mesh
    mesh.primitives.add(#move pane)
    scene.nodes.add(Node{mesh: cast(u32, scene.meshes.count)})
    scene.meshes.add(#move mesh)
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// A mirror sees a white emitter through the back of a thin green pane. The pane should filter
// its light, while an opaque pane in the same position should block it.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene = glossyFloorScene()
    scene.materials[1].emissive = {1, 1, 1}
    scene.materials.add(Material{baseColor: {0.1, 0.9, 0.1, 1}, metallic: 0, roughness: 0, transmission: 1})
    addReflectionPane(ref scene, 1.2, 2)

    let camera  = glossyFloorCamera()
    let eye     = camera.position()
    let mirror  = Vector3{0, -3, -3.25}
    let crossed = eye + (mirror - eye) * (eye.y / (eye.y - mirror.y))
    let seen    = tracedPixelOf(camera, crossed, 96, 64)
    let through = tracedMeanColor(renderGlossyFloor(gpu, ref scene, true, 8), seen)
    scene.materials[2].transmission = 0
    let blocked = tracedMeanColor(renderGlossyFloor(gpu, ref scene, true, 8), seen)
    Console.printf("reflection through a thin pane: RGB % % %, opaque green %\n", through.x, through.y, through.z, blocked.y)
    Swag.require(through.y > through.x + 35 and through.y > blocked.y + 60,
                 "the pane should tint the reflection without blocking the emitter")
}

// A sheet above a mirror is outside the camera ray but inside its reflection. The ray's
// origin must stay below the sheet as the camera moves farther from the same surface.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.03})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0, 0}, emissiveStrength: 1})
    addTracedBox(ref scene, {-6, -0.2, -6}, {6, 0, 6}, 0)
    addTracedBox(ref scene, {-0.3, 0.018, -0.09}, {0.3, 0.022, -0.012}, 1)

    let target = expect gpu.createTarget({width: 97, height: 65})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var radiance: [2] f32
    for distance, index in [3_f32, 24_f32]
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled             = true
        renderer.settings.screenSpace.reflections.enabled = false
        renderer.settings.tracedReflections.enabled       = true
        renderer.settings.tracedReflections.resolution    = .Full
        renderer.settings.tracedReflections.samples       = 1
        renderer.settings.environmentIntensity            = 0.1
        expect renderer.upload(ref scene)

        var camera: OrbitCamera
        camera.distance    = distance
        camera.pitch       = Angle.fromDegrees(30)
        camera.sceneRadius = 16
        for _ in 8
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let color = (expect Prism.readTarget(gpu, target)).pixelColor(48, 32)
        Console.printf("reflection from near sheet at camera distance %: % % %\n", distance, color.r, color.g, color.b)
        Swag.require(cast(s32, color.r) > cast(s32, color.g) + 40, "the reflection ray reaches the red sheet")
        radiance[index] = color.toLinear().x
    }

    Swag.require(radiance[1] > radiance[0] * 0.75, "the reflected sheet keeps its radiance as the camera moves away")
}

// A rough black surface seen directly and in a white mirror under uniform light. The two
// views reach it at the same grazing angle, so both should integrate the same GGX lobe.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 97, height: 65})
    defer gpu.destroyTarget(target)
    var radiance: [2] f32
    for version in 2
    {
        let mirror = version == 1
        var scene: Scene
        scene.materials.add(Material{baseColor: {0, 0, 0, 1}, metallic: 0, roughness: 0.85})
        addTracedBox(ref scene, {-1, 0.2, -3.2}, {1, 0.23, -0.8}, 0)
        if mirror
        {
            scene.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.03})
            addTracedBox(ref scene, {-6, -0.2, -6}, {6, 0, 6}, 1)
        }

        var sky    = Pixel.Image.create(16, 8, .RGBF32)
        let texels = Swag.makeSlice(cast([*] Vector3, sky.pixels.storage()), 16 * 8)
        for ref texel in texels
        {
            deref texel = {1, 1, 1}
        }

        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.toneMapper = .Clamp
        renderer.settings.screenSpace.enabled             = mirror
        renderer.settings.screenSpace.reflections.enabled = false
        renderer.settings.tracedReflections.enabled       = mirror
        renderer.settings.tracedReflections.resolution    = .Full
        renderer.settings.tracedReflections.samples       = 1
        expect renderer.setEnvironment(sky)
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)

        var camera: OrbitCamera
        camera.target      = mirror ? {} : {0, 0.2, -1.6}
        camera.distance    = mirror ? 4 : 5.612
        camera.pitch       = Angle.fromDegrees(mirror ? 7.125 : -7.125)
        camera.sceneRadius = 8
        for _ in 12
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        radiance[version] = (expect Prism.readTarget(gpu, target)).pixelColor(48, 32).toLinear().x
    }

    Console.printf("grazing reflectance of a rough sheet, direct % through mirror %\n", radiance[0], radiance[1])

    // At this roughness the integrated dielectric response is small. An
    // absolute tolerance of 0.08 would accept a completely black mirror.
    // Check both views against the signal above the 8-bit readback floor.
    Swag.require(radiance[0] > 0.01 and Math.abs(radiance[0] - radiance[1]) < 0.4 * radiance[0],
                 "traced reflections integrate the rough surface's specular lobe")
}

// The traced reflection passes are timed on the GPU, and the frame prints what each costs, at
// half resolution, against the same frame with the screen-space lighting alone.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene = glossyFloorScene()
    const Names: [4] string = ["traced reflection trace", "traced reflection resolve", "traced reflections", "traced reflection composition"]
    var gpuMs: [2] f64
    for traced in 2
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled       = true
        renderer.settings.tracedReflections.enabled = traced == 1
        expect renderer.upload(ref scene)
        var world: Prism.RenderWorld
        world.extract(ref scene)
        let target = expect gpu.createTarget({width: 320, height: 180})
        defer gpu.destroyTarget(target)
        for _ in 12
        {
            expect renderer.render(ref world, glossyFloorCamera(), target, {0, 0, 0, 1})
        }

        let stats = renderer.frameStats()
        Swag.require(stats.gpuTimed and stats.passesMs <= stats.gpuMs)
        gpuMs[traced] = stats.recentGpu.median
        if traced
        {
            Swag.require(stats.passMs("ray scene top") == 0, "a static floor reuses its top level")
            for name in Names
            {
                let ms = stats.passMs(name)
                Swag.require(ms > 0, "a traced reflection pass is timed")
                Console.printf("traced reflection cost at 320x180: % % ms\n", name, ms)
            }
        }
    }

    Console.printf("traced reflection cost at 320x180: frame GPU median % ms without, % ms with\n", gpuMs[0], gpuMs[1])
}

// Hybrid reflections need only the base radiance. Switching a screen-space resolve on
// reads a new complete mip chain, including when diffuse tracing shares the hybrid history.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene = glossyFloorScene()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings = cpuRenderSettings()
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.reflections.enabled = true
    renderer.settings.tracedReflections.enabled = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 137, height: 79})
    defer gpu.destroyTarget(target)

    for mode in 4_u32
    {
        let diffuse = mode == 1
        let hybrid  = mode != 2
        let mips    = diffuse or not hybrid
        renderer.settings.screenSpace.diffuse.enabled = diffuse
        renderer.settings.tracedReflections.enabled   = hybrid
        for _ in 3
        {
            expect renderer.render(ref world, glossyFloorCamera(), target, {0, 0, 0, 1})
        }

        let graph = ref renderer.graph
        var banks = 0_u32
        for resource in graph.resources where resource.name == "lit scene"
        {
            Swag.require(resource.texture.isValid() and resource.textureDesc.mipmaps == mips,
                         Format.toString("mode %, previous %, bound %, mipmaps %, expected %", mode, resource.previous,
                                         resource.texture.isValid(), resource.textureDesc.mipmaps, mips))
            banks += 1
        }

        var copies, builds: u32
        var screenTrace, screenResolve, diffuseResolve: bool
        for pass in graph.passes where pass.live
        {
            switch pass.name
            {
            case "lit scene copy":
                copies += 1
                for i in pass.firstList until pass.firstList + pass.listCount
                {
                    for command in graph.lists[i].commands where command.kind == .GenerateMipmaps
                    {
                        builds += 1
                    }
                }

            case "traced reflection screen": screenTrace = true
            case "reflection resolve": screenResolve = true
            case "diffuse resolve": diffuseResolve = true
            }
        }

        Swag.require(banks == 2 and copies == 1 and builds == (mips ? 1 : 0))
        Swag.require(screenTrace == hybrid and screenResolve == not hybrid and diffuseResolve == diffuse)
    }

    discard expect Prism.readTarget(gpu, target)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

func meanReflectionRegion(gpu: IDevice, renderer: *const Renderer, name: string, pixel: struct {x: s32, y: s32})->Vector4
{
    for resource in renderer.graph.resources where resource.name == name and not resource.previous and resource.texture.isValid()
    {
        let image = expect readTexture(gpu, {resource.texture})
        var sum: Vector4
        for y in -1_s32 to 1
        {
            for x in -1_s32 to 1
            {
                sum += texelAt(image, pixel.x + x, image.height - 1 - pixel.y - y)
            }
        }

        return sum / 9
    }

    Swag.require(false, name)
    return {}
}

// A nearer proxy changes the traced hit above the camera. The receiver,
// the lights and a neighboring lobe seeing the blue ceiling stay fixed.
#[Swag.TestTag("integration.renderer.vulkan.streamedproxyreflection")]
#test
{
    let device = openTestDevice({validation: true, shaderFallbacks: false, rayQueries: false})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Scene
    scene.materials.add(Material{metallic: 1, roughness: 0.27})
    scene.materials.add(Material{baseColor: {0, 0, 1, 1}, unlit: true, doubleSided: true})
    scene.materials.add(Material{baseColor: {0.34, 0, 0, 1}, unlit: true, doubleSided: true})
    addTracedBox(ref scene, {-6, -0.2, -6}, {6, 0, 6}, 0)
    addTracedBox(ref scene, {-10, 4, -10}, {10, 4.1, 4}, 1)
    addTracedBox(ref scene, {-4, 3.2, -8}, {-0.25, 3.3, 0}, 2)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings = cpuRenderSettings()
    renderer.settings.environmentIntensity        = 0
    renderer.settings.screenSpace.enabled          = true
    renderer.settings.tracedReflections            = {enabled: true, resolution: .Full, maxRoughness: 0.35, samples: 8, frontLayer: false}
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    // Begin with the proxy withdrawn, inside its unchanged catalog bounds.
    let proxy: [4] Vertex = [{position: {-4, 3.2, -8}, normal: {0, -1, 0}},
                             {position: {-0.25, 3.2, -8}, normal: {0, -1, 0}},
                             {position: {-0.25, 3.2, 0}, normal: {0, -1, 0}},
                             {position: {-4, 3.2, 0}, normal: {0, -1, 0}}]
    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    renderer.rayScene.stage(2, {vertices: proxy, indices: indices}, 0)
    renderer.rayScene.awaitStaged()
    Swag.require(expect renderer.rayScene.update(gpu))
    renderer.rayScene.withdraw(2)
    Swag.require(expect renderer.rayScene.update(gpu))

    const Width  = 64_u32
    const Height = 48_u32
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, 0, 0}, distance: 4, pitch: Angle.fromDegrees(45), sceneRadius: 9}
    let affected = tracedPixelOf(camera, {-0.85, 0, 0}, Width, Height)
    let control  = tracedPixelOf(camera, {0.85, 0, 0}, Width, Height)
    for _ in 28
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let before = meanReflectionRegion(gpu, ref renderer, "traced reflections", affected)
    let beforeAge = meanReflectionRegion(gpu, ref renderer, "traced reflections history length", affected).x
    let controlAge = meanReflectionRegion(gpu, ref renderer, "traced reflections history length", control).x
    Console.printf("before proxy: affected % at age %, control age %\n", before, beforeAge, controlAge)
    Swag.require(before.z > 0.7 and beforeAge > 12 and controlAge > 12)

    renderer.rayScene.stage(2, {vertices: proxy, indices: indices}, 0)
    renderer.rayScene.awaitStaged()
    Swag.require(expect renderer.rayScene.update(gpu))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    let raw = meanReflectionRegion(gpu, ref renderer, "traced reflection resolve", affected)
    let after = meanReflectionRegion(gpu, ref renderer, "traced reflections", affected)
    let afterAge = meanReflectionRegion(gpu, ref renderer, "traced reflections history length", affected).x
    let stable = meanReflectionRegion(gpu, ref renderer, "traced reflections", control)
    let stableAge = meanReflectionRegion(gpu, ref renderer, "traced reflections history length", control).x
    Console.printf("after proxy: raw %, affected % at age %, control % at age %\n", raw, after, afterAge, stable, stableAge)
    Swag.require(raw.x > 0.28 and raw.z < 0.1, "the current rays see the nearer red proxy")
    Swag.require(after.x > 0.27 and after.z < 0.12 and afterAge < 3, "the changed traced reflection releases stale radiance")
    Swag.require(stable.z > 0.7 and stableAge > controlAge, "the unrelated lobe keeps its accumulation")
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A ceiling outside the camera image shows a live producer only in the observer that binds it.
#[Swag.TestTag("integration.renderer.vulkan.viewtracetexture")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Scene
    scene.materials.add({baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0})
    scene.materials.add({baseColor: {1, 1, 1, 1}, unlit: true})
    addTracedBox(ref scene, {-6, -0.2, -6}, {6, 0, 6}, 0)
    addTracedBox(ref scene, {-20, 3.5, -20}, {20, 4, 20}, 1)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings.screenSpace.enabled = true
    renderer.settings.tracedReflections.enabled = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let feed = expect gpu.createTarget({width: 16, height: 16, sampled: true})
    let boundTarget = expect gpu.createTarget({width: 49, height: 33})
    let plainTarget = expect gpu.createTarget({width: 49, height: 33})
    defer
    {
        gpu.destroyTarget(plainTarget)
        gpu.destroyTarget(boundTarget)
        gpu.destroyTarget(feed)
    }

    var settings = cpuRenderSettings()
    settings.environmentIntensity = 0
    settings.exposure.scale = 1
    settings.shadows.enabled = false
    var observer = settings
    observer.screenSpace.enabled = true
    observer.screenSpace.antiAliasing.enabled = false
    observer.screenSpace.reflections.enabled = false
    observer.screenSpace.diffuse.enabled = false
    observer.screenSpace.occlusion.enabled = false
    observer.tracedReflections = {enabled: true, resolution: .Full, maxRoughness: 0.17, samples: 1}
    let camera = glossyFloorCamera()
    var far = camera
    far.target.x += 1000
    Swag.require(renderer.rayScene.uploaded)
    let binding: [1] ViewTexture = [{material: 1, target: feed}]
    var views: [3] RenderView = [
        {view: renderer.createView(), camera: far, target: feed, settings: settings},
        {view: renderer.createView(), camera: camera, target: boundTarget, settings: observer, textures: binding},
        {view: renderer.createView(), camera: camera, target: plainTarget, settings: observer}]
    for green in [false, true]
    {
        views[0].background = green ? Vector4{0.07, 0.6, 0.1, 1} : Vector4{0.6, 0.07, 0.1, 1}
        expect renderer.renderViews(ref world, views)
        var traced = false
        for pass in renderer.graph.passes where pass.live and pass.name == "traced reflection trace"
        {
            traced = true
        }

        Swag.require(traced, "the comparison needs a traced mirror")
        let source = (expect Prism.readTarget(gpu, feed)).pixelColor(8, 8)
        let bound  = (expect Prism.readTarget(gpu, boundTarget)).pixelColor(24, 16)
        let plain  = (expect Prism.readTarget(gpu, plainTarget)).pixelColor(24, 16)
        Console.printf("View texture through mirror, green %: feed % % %, bound % % %, unbound % % %\n", green,
                       source.r, source.g, source.b, bound.r, bound.g, bound.b, plain.r, plain.g, plain.b)
        let high = green ? bound.g : bound.r
        let low  = green ? bound.r : bound.g
        Swag.require(high > 100 and low < 55 and bound.b < 65, "the mirror must reflect the current producer color")
        Swag.require(plain.r > 150 and plain.g > 150 and plain.b > 150, "the unbound mirror must keep the authored material")
        Swag.require(Math.abs(cast(s32, high) - cast(s32, green ? source.g : source.r)) <= 12, "decode the view attachment before lighting")
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// A reflected slab outside the frame requests its fine page from the offscreen partition.
#[Swag.TestTag("integration.renderer.vulkan.virtualreflections")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene = glossyFloorScene()
    scene.materials[0].roughness = 0
    scene.materials[1] = {baseColor: {1, 1, 1, 1}, unlit: true, doubleSided: true}
    let slab = ref scene.meshes[1].primitives[0]
    var uv: Array!{Vector2}
    uv.resize(slab.positions.count)
    for ref point in uv
    {
        deref point = {64.5 / 256, 0.5}
    }

    slab.texCoordSets.add(#move uv)
    var source = Pixel.Image.create(256, 8, .RGBA8)
    source.fill(Pixel.Color.fromRgb(0, 255, 0))
    for y in 8_u64
    {
        let at = (y * 256 + 64) * 4
        source.pixels[at] = 255
        source.pixels[at + 1] = 0
    }

    var files = documentFiles()
    let path = files.write("reflected-virtual-slab.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref source, {usage: .Color})
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.reflections.enabled = false
    renderer.settings.tracedReflections.enabled = true
    renderer.settings.environmentIntensity = 0
    renderer.settings.toneMapper = .Clamp
    expect renderer.upload(ref scene)
    expect renderer.bindVirtualBaseColor(1, path.toString(), capacity: 9, budget: 4 * 1024 * 1024)
    var world: RenderWorld
    world.extract(ref scene)
    let camera = glossyFloorCamera()
    Swag.require(tracedPixelOf(camera, {0, 2.4, -2.5}, 96, 64).y < 0)
    let eye = camera.position()
    let mirror = Vector3{0, -3, -3.25}
    let crossed = eye + (mirror - eye) * (eye.y / (eye.y - mirror.y))
    let seen = tracedPixelOf(camera, crossed, 96, 64)
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)

    for _ in 4
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let coarse = tracedMeanColor(expect Prism.readTarget(gpu, target), seen)
    for ticket in renderer.graph.submissions()
    {
        expect gpu.wait(ticket)
    }

    let feedback = expect renderer.takeVirtualBaseColorFeedback()
    Swag.require(feedback.requests.count == 1 and not feedback.offscreenOverflow)
    let demand = feedback.requests[0]
    Swag.require(demand.material == 1 and demand.offscreen and demand.samples > 0)
    Swag.require(demand.page.mip == 0 and demand.page.x == 0 and demand.page.y == 0)
    Swag.require(expect renderer.requestVirtualBaseColorPage(1, demand.page))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let fine = tracedMeanColor(expect Prism.readTarget(gpu, target), seen)
    Console.printf("Reflected virtual pages: % offscreen samples, coarse RGB %/%/%, fine RGB %/%/%\n",
                   demand.samples, coarse.x, coarse.y, coarse.z, fine.x, fine.y, fine.z)
    Swag.require(coarse.y > 50 and fine.x > coarse.x + 35 and fine.y < coarse.y - 35)
    Swag.require(device.stats().stateMismatches == 0)
}
