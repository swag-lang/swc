#global private

using Core, Core.Math

// Side of the room images: odd, so that the center pixel looks along the camera axis.
const RoomSize = 17_u32

// Returns the linear value of `channel` of the pixel at `x`, `y`, decoded from sRGB.
func linearAt(image: Pixel.Image, x, y: s32, channel: u32 = 0)->f32
{
    let color = image.pixelColor(x, y)
    let code  = channel == 0 ? color.r : (channel == 1 ? color.g : color.b)
    let value = cast(f32, code) / 255
    return value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4)
}

// Writes the closed room of two meters a side of the probe tests, each face cut into a grid so
// that it cooks into levels of detail: a white floor and back and front walls, a red wall at
// x = -1, a green wall at x = 1, and a ceiling glowing white at half a nit. Returns its path.
func writeRoomDocument(files: *DocumentFiles)->String
{
    let faces: [6] DocumentFace = [{{0, 0, 0}, {1, 0, 0}, {0, 0, 1}, 0},
                                   {{0, 2, 0}, {0, 0, 1}, {1, 0, 0}, 3},
                                   {{-1, 1, 0}, {0, 0, 1}, {0, 1, 0}, 1},
                                   {{1, 1, 0}, {0, 1, 0}, {0, 0, 1}, 2},
                                   {{0, 1, -1}, {0, 1, 0}, {1, 0, 0}, 0},
                                   {{0, 1, 1}, {1, 0, 0}, {0, 1, 0}, 0}]
    let materials: [4] string = ["{\"pbrMetallicRoughness\": {\"baseColorFactor\": [0.8, 0.8, 0.8, 1], \"metallicFactor\": 0, \"roughnessFactor\": 1}}",
                                 "{\"pbrMetallicRoughness\": {\"baseColorFactor\": [0.8, 0.05, 0.05, 1], \"metallicFactor\": 0, \"roughnessFactor\": 1}}",
                                 "{\"pbrMetallicRoughness\": {\"baseColorFactor\": [0.05, 0.8, 0.05, 1], \"metallicFactor\": 0, \"roughnessFactor\": 1}}",
                                 "{\"pbrMetallicRoughness\": {\"baseColorFactor\": [0, 0, 0, 1], \"metallicFactor\": 0, \"roughnessFactor\": 1}, \"emissiveFactor\": [1, 1, 1], \"extensions\": {\"KHR_materials_emissive_strength\": {\"emissiveStrength\": 0.5}}}"]
    return writeFacesDocument(files, faces, 8, materials)
}

// Returns a renderer that cooks into `directory`, without environment light, whose probe volume
// of `counts` probes `spacing` apart updates every probe each frame, with the scene uploaded.
func probeRenderer(gpu: Prism.IDevice, scene: *const Prism.Scene, directory: string, counts: [3] u32, spacing: f32, environment: f32 = 0, proxyError: f32 = 0.5)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    result.settings.toneMapper = .Clamp
    result.settings.environmentIntensity = environment
    result.setMeshLevelFade(0)
    with ref result.settings.globalIllumination
    {
        .enabled      = true
        .probeCounts  = counts
        .probeSpacing = spacing
        .cascades     = 1
        .raysPerProbe = 64
        .rayBudget    = counts[0] * counts[1] * counts[2] * 64
        .proxyError   = proxyError
    }

    expect result.upload(scene)
    return result
}

// Renders `frames` frames of `world` and returns the last one.
func probeFrames(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, frames: u32)->Pixel.Image
{
    for _ in frames
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// The room streamed with `deferMeshBuffers` is lit by the probes once its proxies entered the
// traced scene, as the room imported synchronously is: the probes trace its coarse proxies, of
// fewer triangles and no error, and converge to the same floor and the same color bleeding.
// Then the camera turns above the floor: the drawn levels follow it, the traced scene does not
// change, no edit of the light restarts the probes, and the floor under the camera varies from
// frame to frame no more than in the imported room.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.GlobalIllumination.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: RoomSize, height: RoomSize})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeRoomDocument(ref files)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0, 0}
    camera.distance    = 1.5
    camera.pitch       = Angle.fromDegrees(89)
    camera.sceneRadius = 12

    const Frames = 24_u32
    let center = cast(s32, RoomSize / 2)
    let side   = 2
    let far    = cast(s32, RoomSize) - 1 - side

    var scene = expect Prism.Scene.load(path.toString())
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var imported      = probeRenderer(gpu, ref scene, directory.toString(), [5, 6, 5], 0.5)
    let reference     = probeFrames(gpu, ref imported, ref world, camera, target, Frames)
    let fullTriangles = imported.rayScene.stats().triangles

    var streamedScene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    var streamedWorld: Prism.RenderWorld
    streamedWorld.extract(ref streamedScene)
    var renderer = probeRenderer(gpu, ref streamedScene, directory.toString(), [5, 6, 5], 0.5)
    drawMeshesUntil(ref renderer, ref streamedWorld, camera, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().proxies == 6)
    let streamed = probeFrames(gpu, ref renderer, ref streamedWorld, camera, target, Frames)
    let stats    = renderer.meshStreamingStats()
    Console.printf("room: traced triangles % streamed against % imported, % updates\n", stats.tracedTriangles, fullTriangles, stats.tracedUpdates)
    Swag.require(stats.tracedTriangles < fullTriangles, "the proxies are not coarser than the imported room")

    let floor = linearAt(reference, center, center)
    let fed   = linearAt(streamed, center, center)
    Console.printf("room: floor % streamed against % imported\n", fed, floor)
    Swag.require(floor > 0.1, "the glowing ceiling does not light the imported floor")
    Swag.require(Math.abs(fed - floor) < floor * 0.1, "the streamed room does not converge to the light of the imported one")
    let bleed         = (linearAt(reference, side, center, 0) - linearAt(reference, side, center, 1)) * (linearAt(reference, far, center, 0) - linearAt(reference, far, center, 1))
    let streamedBleed = (linearAt(streamed, side, center, 0) - linearAt(streamed, side, center, 1)) * (linearAt(streamed, far, center, 0) - linearAt(streamed, far, center, 1))
    Swag.require(bleed < 0 and streamedBleed < 0, "the colored walls do not bleed onto the streamed floor")

    // A turn of the camera above the floor, through both renderers: returns the range of the
    // floor under the camera.
    func turn(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, center: s32)->f32
    {
        var lowest  = Swag.F32.Max
        var highest = 0_f32
        var orbit   = camera
        for _ in 24
        {
            orbit.orbit(Angle.fromDegrees(15), Angle.fromDegrees(0))
            let value = linearAt(probeFrames(gpu, renderer, world, orbit, target, 1), center, center)
            lowest  = Math.min(lowest, value)
            highest = Math.max(highest, value)
        }

        return highest - lowest
    }

    let revision = renderer.rayScene.revision
    let edited   = renderer.globalIllumination.lightingFrame
    let still    = turn(gpu, ref imported, ref world, camera, target, center)
    let moving   = turn(gpu, ref renderer, ref streamedWorld, camera, target, center)
    Console.printf("room: floor range % streamed against % imported while turning\n", moving, still)
    Swag.require(renderer.rayScene.revision == revision and renderer.globalIllumination.lightingFrame == edited, "the turn changed the traced scene")
    Swag.require(moving <= still * 1.5 + 0.01, "the probes of the streamed room flicker while the camera turns")
}

// Returns the mean green code of a frame of `size` by `size`.
func meanGreen(image: Pixel.Image, size: u32)->f32
{
    var sum = 0_f32
    for y in size
    {
        for x in size
        {
            sum += cast(f32, image.pixelColor(cast(s32, x), cast(s32, y)).g)
        }
    }

    return sum / cast(f32, size * size)
}

// A rippled metal ground under the sky, its waves cooked into levels of detail that flatten
// them, reflects the sky through traced reflections and is lit by probes. The traced scene holds
// its coarsest level, a surface above the valleys of the drawn one: a reflection ray leaving a
// valley skips the proxy within the instance's offset of its surface, and the probes count their
// hits on it as far as the drawn surface may lie behind, so the ground is not darker than when
// the finest level is traced. Without the offset, the rays leaving the valleys hit the proxy
// above them and darken the ground.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    const Size = 96_u32
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.GlobalIllumination.isSupported(gpu) or not TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 48, 0.15)
    var scene = expect Prism.Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.5})
    scene.meshes[0].primitives[0].material = 0
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.distance    = 1.2
    camera.sceneRadius = 2
    camera.orbit(Angle.fromDegrees(20), Angle.fromDegrees(60))

    // Renders the ground with the traced scene holding the level `proxyError` gives, the
    // instances carrying its error when `offsets`, and returns the frame and that error.
    func groundFrame(gpu: Prism.IDevice, scene: *const Prism.Scene, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, directory: string, proxyError: f32, offsets: bool)->struct {image: Pixel.Image, error: f32}
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        renderer.settings.toneMapper                = .Clamp
        renderer.settings.environmentIntensity      = 0.3
        renderer.settings.solarSky.enabled          = false
        renderer.settings.screenSpace.enabled       = true
        renderer.settings.tracedReflections.enabled = true
        renderer.setMeshLevelFade(0)
        renderer.setMeshLevelError(0)
        with ref renderer.settings.globalIllumination
        {
            .enabled      = true
            .probeCounts  = [12, 12, 12]
            .probeSpacing = 0.2
            .cascades     = 1
            .raysPerProbe = 64
            .rayBudget    = 12 * 12 * 12 * 64
            .proxyError   = proxyError
        }

        expect renderer.upload(scene)
        renderer.rayScene.offsets = offsets
        drawMeshesUntil(ref renderer, world, camera, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().proxies == 1)
        var result: #returntype
        result.image = probeFrames(gpu, ref renderer, world, camera, target, 32)
        result.error = renderer.rayScene.errors[0]
        return result
    }

    let exact    = groundFrame(gpu, ref scene, ref world, camera, target, directory.toString(), 1e-6, true)
    let coarse   = groundFrame(gpu, ref scene, ref world, camera, target, directory.toString(), 1e6, true)
    let unbiased = groundFrame(gpu, ref scene, ref world, camera, target, directory.toString(), 1e6, false)
    Swag.require(exact.error == 0 and coarse.error > 0.1, "the proxies are not the levels the test needs")

    // The frames are noisy pixel by pixel; their means are not.
    let reference = meanGreen(exact.image, Size)
    let acne      = reference - meanGreen(unbiased.image, Size)
    let remained  = reference - meanGreen(coarse.image, Size)
    Console.printf("waves: proxy error %, ground darker by % codes on average without the offset, % with it\n", coarse.error, acne, remained)
    Swag.require(acne > 10, "a coarse proxy without an offset does not darken the ground: the test shows nothing")
    Swag.require(remained * 4 < acne, "the traced rays see the coarse proxy in place of the ground it stands for")
}

// A refit keeps the device buffer and updates the changed nodes in place. Read every node back
// to catch incorrect offsets or a missed ancestor when several refits reuse the same storage.
#[Swag.TestTag("integration.renderer.vulkan.rayrefit")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var scene = screenCube()
    let emittingMaterial = cast(u32, scene.materials.count)
    scene.materials.add(Material{emissive: {1, 0.5, 0.25}})
    var lamp = scene.meshes[0]
    lamp.primitives[0].material = emittingMaterial
    let lampMesh = cast(u32, scene.meshes.count)
    scene.meshes.add(#move lamp)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let settings = RenderSettings{globalIllumination: {enabled: true}}
    expect renderer.upload(ref scene, [settings])
    var world: RenderWorld
    world.extract(ref scene)
    let moved = world.instanceOf(0)
    Swag.require(world.updateBakedIrradiance(moved.slot, 3))
    world.notePlacementChange()
    let secondary = world.add(0, Matrix4x4.createTranslation({2, 0, 0}))
    let emitter = world.add(lampMesh, Matrix4x4.createTranslation({0, 0, 5}))
    for i in 2 until 128
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, i % 16) * 2, cast(f32, i / 16) * 2, 0}))
    }

    var camera: OrbitCamera
    camera.target = {1000, 1000, 1000}
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {})
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    let rays = ref renderer.rayScene
    let buffer = rays.tlasNodeArray.buffer
    let records = rays.instanceArray.buffer
    let lights = rays.lightArray.buffer
    let lightBytes = rays.lights.count * #sizeof(EmissiveTriangle)
    let originalLights = readFloats(gpu, lights, 0, lightBytes / #sizeof(f32))
    let irradiance = rays.irradianceArray.buffer
    let irradianceBytes = rays.orderedIrradiance.count * #sizeof(u32)
    let buildCost = rays.placementBuildCost
    Swag.require(buffer.isValid() and buildCost > 0 and rays.lightWeights.count == 12)
    for x in [-1.0_f32, -2, 0]
    {
        world.setTransform(moved, Matrix4x4.createTranslation({x, 0, 0}))
        world.setTransform(secondary, Matrix4x4.createTranslation({2 + x * 0.25, 0, 0}))
        expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
        Swag.require(rays.tlasNodeArray.buffer.id == buffer.id and rays.placementBuildCost == buildCost)
        let size = rays.tlasNodes.count * #sizeof(Gpu.BvhNode)
        let uploaded = readFloats(gpu, buffer, 0, size / #sizeof(f32))
        Swag.require(Memory.compare(uploaded.toSlice().buffer, rays.tlasNodes.toSlice().buffer, size) == 0)
        Swag.require(rays.instanceArray.buffer.id == records.id)
        let recordBytes = rays.ordered.count * #sizeof(TracedInstance)
        let uploadedRecords = readFloats(gpu, records, 0, recordBytes / #sizeof(f32))
        Swag.require(Memory.compare(uploadedRecords.toSlice().buffer, rays.ordered.toSlice().buffer, recordBytes) == 0)
        Swag.require(rays.lightArray.buffer.id == lights.id)
        let uploadedLights = readFloats(gpu, lights, 0, lightBytes / #sizeof(f32))
        Swag.require(Memory.compare(uploadedLights.toSlice().buffer, originalLights.toSlice().buffer, lightBytes) == 0)
        Swag.require(rays.irradianceArray.buffer.id == irradiance.id and rays.orderedIrradiance[rays.orderedLocations[0]] == 3)
        let uploadedIrradiance = readFloats(gpu, irradiance, 0, irradianceBytes / #sizeof(f32))
        Swag.require(Memory.compare(uploadedIrradiance.toSlice().buffer, rays.orderedIrradiance.toSlice().buffer, irradianceBytes) == 0)
    }

    let lightRevision = rays.lightRevision
    world.setTransform(emitter, Matrix4x4.createTranslation({0, 0, 6}))
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.lightRevision == lightRevision and rays.lightArray.buffer.id == lights.id)
    let movedLights = readFloats(gpu, lights, 0, lightBytes / #sizeof(f32))
    Swag.require(Memory.compare(movedLights.toSlice().buffer, originalLights.toSlice().buffer, lightBytes) != 0)
    Swag.require(Memory.compare(movedLights.toSlice().buffer, rays.lights.toSlice().buffer, lightBytes) == 0)
}
