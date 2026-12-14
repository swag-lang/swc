#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

func emissiveLuma(color: Pixel.Color)->f32 => color.r * 0.2126 + color.g * 0.7152 + color.b * 0.0722

struct EmissiveDifference
{
    energy: f64
    spikes: u32
}

// Include the bright silhouettes, the grout and the flat receiving panels in the same window.
func emissiveDifference(previous, current: *const Pixel.Image, stats: *EmissiveDifference)
{
    for y in 150 until 242
    {
        for x in 140 until 500
        {
            let delta = emissiveLuma(current.pixelColor(x, y)) - emissiveLuma(previous.pixelColor(x, y))
            stats.energy += delta * delta
            if Math.abs(delta) > 4
            {
                stats.spikes += 1
            }
        }
    }
}

func emissiveReceiver(image: *const Pixel.Image, left: s32)->f32
{
    var total = 0.0_f32
    for y in 201 until 221
    {
        for x in left until left + 20
        {
            total += emissiveLuma(image.pixelColor(x, y))
        }
    }

    return total / 400
}

// With no environment or punctual lights, the wall's brightness comes from the cubes.
// Follow every frame through four jitter cycles and compare the last moving frame with
// the same view at rest to catch both shimmer and trails left by the bright silhouettes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("khronos/emissive-strength-test.glb"))
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 640, height: 360})
    defer gpu.destroyTarget(target)
    let black = Vector4{0, 0, 0, 1}

    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.High)
    renderer.settings.autoExposure.enabled = false
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    expect renderer.upload(ref scene)

    var camera: OrbitCamera
    camera.fitScene(ref scene)
    camera.distance = 16
    camera.target   = {}
    for 160
    {
        expect renderer.render(ref world, camera, target, black)
    }

    var previous = expect gpu.readTarget(target)
    let bright   = emissiveReceiver(ref previous, 455)
    let dim      = emissiveReceiver(ref previous, 165)
    Swag.require(dim > 10 and bright > dim * 2, "the wall lost the relative bounce from the weak and strong emitters")
    var stats: EmissiveDifference
    for 32
    {
        expect renderer.render(ref world, camera, target, black)
        let current = expect gpu.readTarget(target)
        emissiveDifference(ref previous, ref current, ref stats)
        previous = current
    }

    const Pixels = 360 * 92
    let rms      = Math.sqrt(stats.energy / (32 * Pixels))
    let fraction = cast(f32, stats.spikes) / (32 * Pixels)
    Console.printf("Emissive wall: bounce % and %, consecutive RMS %, fraction over four codes %\n", dim, bright, rms, fraction)
    Swag.require(rms < 1.5 and fraction < 0.02, "emissive lighting flickers in consecutive stationary frames")

    for 16
    {
        camera.orbit(Angle.fromDegrees(0.35), Angle.fromDegrees(0.12))
        camera.target.x += 0.035
        camera.distance -= 0.08
        expect renderer.render(ref world, camera, target, black)
    }

    let moving = expect gpu.readTarget(target)
    for 48
    {
        expect renderer.render(ref world, camera, target, black)
    }

    let stopped = expect gpu.readTarget(target)
    stats = {}
    emissiveDifference(ref moving, ref stopped, ref stats)
    let residual = Math.sqrt(stats.energy / Pixels)
    Console.printf("Emissive wall after travel: RMS %\n", residual)
    Swag.require(residual < 12, "emissive surfaces leave a trail after camera travel")
}

// A glossy conductor has no diffuse response. When the screen ray cannot supply its
// incident light, the visible emitter must still illuminate the metal through the probes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        return
    }

    var scene = expect Scene.load(testFixturePath("khronos/emissive-strength-test.glb"))
    let wall  = ref scene.materials[materialNamed(scene, "FlatBackdrop")]
    wall.metallic  = 1
    wall.roughness = 0.18
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fitScene(ref scene)
    camera.distance = 16
    camera.target   = {}

    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.High)
    renderer.settings.autoExposure.enabled = false
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.screenSpace.enabled  = false
    renderer.settings.bloom.intensity      = 0
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 320, height: 180})
    defer gpu.destroyTarget(target)
    let black = Vector4{0, 0, 0, 1}
    for 160
    {
        expect renderer.render(ref world, camera, target, black)
    }

    let lit = expect gpu.readTarget(target)
    renderer.settings.globalIllumination.enabled = false
    expect renderer.render(ref world, camera, target, black)
    let direct = expect gpu.readTarget(target)
    var bounce = 0.0_f32
    for y in 101 until 111
    {
        for x in 228 until 238
        {
            bounce += emissiveLuma(lit.pixelColor(x, y)) - emissiveLuma(direct.pixelColor(x, y))
        }
    }

    Console.printf("Emissive wall: light reflected by polished metal %\n", bounce / 100)
    Swag.require(bounce / 100 > 10, "a polished metal lost the incident light from local emissive surfaces")
}

// Project a small patch in world space so the same material is measured in each view.
func emissiveWorldPatch(image: *const Pixel.Image, camera: OrbitCamera, point: Vector3)->f32
{
    let aspect = cast(f32, image.width) / cast(f32, image.height)
    let ndc    = camera.viewMatrix().multiplied(camera.projectionMatrix(aspect)).transformPoint(point)
    let px     = cast(s32, (1 + ndc.x) * 0.5 * image.width)
    let py     = cast(s32, (1 - ndc.y) * 0.5 * image.height)
    var sum    = 0.0_f32
    for y in py - 1 to py + 1
    {
        for x in px - 1 to px + 1
        {
            sum += emissiveLuma(image.pixelColor(x, y))
        }
    }

    return sum / 9
}

// The back wall above the strongest emitter stays visible as the eye rises out of
// the scene. Its finest probe cascade must keep lighting the wall throughout the orbit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("khronos/emissive-strength-test.glb"))
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 480, height: 320})
    defer gpu.destroyTarget(target)
    let black    = Vector4{0, 0, 0, 1}
    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.High)
    renderer.settings.autoExposure.enabled = false
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.bloom.intensity      = 0
    expect renderer.upload(ref scene)

    let receiver = Vector3{6.22, 1.38, -2}
    let emitter  = Vector3{6, 0, 0.5}
    var camera: OrbitCamera
    camera.fitScene(ref scene)
    camera.distance = 16
    camera.target   = receiver
    for 160
    {
        expect renderer.render(ref world, camera, target, black)
    }

    let initial  = expect gpu.readTarget(target)
    let bounce   = emissiveWorldPatch(ref initial, camera, receiver)
    let emission = emissiveWorldPatch(ref initial, camera, emitter)
    Swag.require(bounce > 100 and emission > bounce)

    var lowest        = bounce
    var highest       = bounce
    var emissionDelta = 0.0_f32

    // Include consecutive frames on both arcs and a hold at the top, where the old
    // camera-centered volume eventually lost over two thirds of the wall luminance.
    for frame in 140
    {
        let pitch = Math.clamp(Math.min(frame + 1, 139 - frame), 0, 38)
        camera.pitch = Angle.fromDegrees(cast(f32, pitch))
        expect renderer.render(ref world, camera, target, black)
        let image = expect gpu.readTarget(target)
        let light = emissiveWorldPatch(ref image, camera, receiver)
        lowest        = Math.min(lowest, light)
        highest       = Math.max(highest, light)
        emissionDelta = Math.max(emissionDelta, Math.abs(emissiveWorldPatch(ref image, camera, emitter) - emission))
    }

    Console.printf("Emissive orbit: wall range % to %, emitter drift %\n", lowest, highest, emissionDelta)
    Swag.require(highest - lowest < 12, "orbiting the emitter changes the diffuse light on the same wall patch")
    Swag.require(emissionDelta < 5, "the emitter radiance changes with viewing elevation")
}

// Track the back wall from the first frame. Total downward excursions distinguish a
// patch that keeps darkening and brightening from one that just gets lit gradually.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("khronos/emissive-strength-test.glb"))
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fitScene(ref scene)
    camera.distance = 16
    camera.target   = {}
    let target = expect gpu.createTarget({width: 480, height: 320})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu)
    renderer.settings.setQuality(.High)
    renderer.settings.autoExposure.enabled = false
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.screenSpace.enabled  = false
    renderer.settings.bloom.intensity      = 0
    expect renderer.upload(ref scene)

    var previous, drops, maximum, settled, early: [5] f32
    for frame in 160
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let image = expect gpu.readTarget(target)
        for panel in 5
        {
            let point = Vector3{cast(f32, panel) * 3 - 6, 1.38, -2}
            let light = emissiveWorldPatch(ref image, camera, point)
            let drop  = Math.max(previous[panel] - light, 0)
            drops[panel]    += drop
            maximum[panel]  = Math.max(maximum[panel], drop)
            previous[panel] = light
            if frame >= 16 and frame < 32
            {
                early[panel] += light / 16
            }

            if frame >= 144
            {
                settled[panel] += light / 16
            }
        }
    }

    for panel in 5
    {
        Console.printf("Probe warmup panel %: dips %, peak %, early %, settled %\n", panel, drops[panel], maximum[panel], early[panel], settled[panel])
        Swag.require(maximum[panel] < 6 and drops[panel] < 22, "a receiving panel repeatedly darkens during probe convergence")
        Swag.require(early[panel] > 0.85 * settled[panel], "the probes take too long to light the wall")
    }

    Swag.require(settled[0] > 25 and settled[4] > 145, "the emitters lost their diffuse bounce")
}
