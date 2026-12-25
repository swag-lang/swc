#global private

using Core, Core.Math

// At one cell inside the fine grid, the receiving floor still gets half its
// irradiance from the next cascade. The coarser grids keep their existing reach.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    const volume   = """
        #version 450
        layout(local_size_x = 1) in;
        PRISM_PUSH_CONSTANTS { uint result; };
        PRISM_BUFFER(Coverage) { float values[]; } PRISM_BUFFER_INSTANCE(coverage);
        uvec4 probeVolumeTexel(uint index)
        {
            if (index == 0u)
                return uvec4(8u, 8u, 8u, 3u);
            return (index & 1u) != 0u ? floatBitsToUint(vec4(1.0, 1.0, 0.0, 1.0)) : uvec4(0u);
        }
        uvec4 probeDataTexel(uint index) { return uvec4(0u); }
        vec4 probeSampleAtlas(uint textureIndex, uint samplerIndex, vec2 uv) { return vec4(0.0); }
        """
    const sampling = #include("../../../src/lighting/shaders/probes.glsl")
    const dispatch = """
        void main()
        {
            prismBuffer(coverage, result).values[0] = probeCascadeCoverage(0u, vec3(0.5, 3.0, 3.0));
            prismBuffer(coverage, result).values[1] = probeCascadeCoverage(0u, vec3(1.0, 3.0, 3.0));
            prismBuffer(coverage, result).values[2] = probeCascadeCoverage(0u, vec3(2.0, 3.0, 3.0));
            prismBuffer(coverage, result).values[3] = probeCascadeCoverage(1u, vec3(0.5, 3.0, 3.0));
            prismBuffer(coverage, result).values[4] = probeCascadeCoverage(2u, vec3(-0.5, 3.0, 3.0));
        }
        """
    var shader = String.from(volume)
    shader += cast(string, sampling)
    shader += dispatch
    let pipeline = expect gpu.createComputePipeline({shaders: {glslCompute: shader, name: "test.probecourtyard"}, pushConstantBytes: 4})
    defer gpu.destroyPipeline(pipeline)
    let values = expect gpu.createBuffer({size: 20, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(values)
    let entry = expect gpu.createBufferDescriptor(values, 0, 0)
    defer gpu.destroyDescriptor(entry)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(values, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(entry.index)
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(values, .ShaderWrite, .AnyRead))
    discard expect submitList(gpu, ref commands)
    let actual = readFloats(gpu, values, 0, 5)
    Swag.require(actual[0] == 0.15625 and actual[1] == 0.5 and actual[2] == 1)
    Swag.require(actual[3] == 0.5 and actual[4] == 0.5)
}

// Opening a scene with manual probe spacing must retain the scene fit for a
// later switch to Auto, as when resetting a Scope view without reloading it.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let scene = expect Scene.load(testFixturePath("courtyard-porch.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu)
    let options  = RenderOptions{}
    Swag.require(options.quality == .High)
    renderer.settings = options.render
    Swag.require(renderer.settings.globalIllumination.enabled)
    Swag.require(renderer.settings.screenSpace.diffuse.enabled)
    Swag.require(renderer.settings.screenSpace.occlusion.enabled)
    Swag.require(renderer.settings.screenSpace.antiAliasing.enabled)
    Swag.require(renderer.settings.tracedReflections.enabled)
    renderer.settings.globalIllumination.probeSpacing = 1
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.globalIllumination.traceRayQuery == gpu.features().rayQuery)
    Swag.require(renderer.globalIllumination.volume.spacing[1] == 2)

    renderer.settings.globalIllumination.probeSpacing = 0
    camera.target.x += 5.98
    expect renderer.render(ref world, camera, target, {})
    let middle = renderer.globalIllumination.volume.spacing[1]
    Swag.check(middle == 1.5, Format.toString("Courtyard middle probe spacing after switching to Auto: %", middle))
}

// The slow pan past the red panels must keep the converged grid over the
// plaster. The slightly narrower framing still needs more than a quarter-meter grid.
#[Swag.TestTag("integration.renderer.vulkan")]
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

    let scene = expect Scene.load(testFixturePath("courtyard-porch.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    camera.distance = 2
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 164, height: 90})
    defer gpu.destroyTarget(target)

    camera.yaw    = Angle.fromDegrees(70)
    camera.pitch  = Angle.fromDegrees(-5)
    camera.target = Vector3{-5.35, 1.65, -6.25} - camera.axes().back * camera.distance
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.globalIllumination.volume.spacing[0] == 0.5)

    camera.yaw    = Angle.fromDegrees(76.5)
    camera.pitch  = Angle.fromDegrees(-3.1)
    camera.target = Vector3{-5.26, 1.65, -5.15} - camera.axes().back * camera.distance
    for 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let pitch = renderer.globalIllumination.volume.spacing[0]
    Swag.check(pitch == 0.5, Format.toString("Courtyard wall probe spacing after panning: %", pitch))
}

// Panning from the authored camera into the arcade keeps the far wall lit.
#[Swag.TestTag("integration.renderer.vulkan.long")]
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

    let scene = expect Scene.load(testFixturePath("courtyard-porch.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    with ref renderer.settings
    {
        .setQuality(.High)
        .resolution.dynamic   = false     // The image must not depend on the frame time of the device.
        .samples = 1
        .autoExposure.enabled = false
        .screenSpace.enabled  = false
        .solarSky.enabled     = false
    }

    var sky    = Pixel.Image.create(16, 8, .RGBF32)
    let texels = cast([*] f32, sky.pixels.storage())
    for channel in 16 * 8 * 3
    {
        texels[channel] = 0.5
    }

    expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                         irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 192, height: 128})
    defer gpu.destroyTarget(target)
    for 40
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let start = camera.target.x
    for frame in 36
    {
        camera.target.x = start - 5.98 * cast(f32, frame + 1) / 36
        expect renderer.render(ref world, camera, target, {})
    }

    for 48
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let image = expect gpu.readTarget(target)

    func meanRed(image: Pixel.Image, x0, x1, y0, y1: u32)->f32
    {
        var sum = 0_f32
        for y in y0 until y1
        {
            for x in x0 until x1
            {
                sum += cast(f32, image.pixelColor(x, y).r)
            }
        }

        return sum / cast(f32, (x1 - x0) * (y1 - y0))
    }

    // Both patches have the same red material. The back wall should still
    // receive daylight through the open side, like the nearer panels.
    let backWall = meanRed(image, 89, 92, 57, 69)
    let panel    = meanRed(image, 48, 53, 58, 76)
    Swag.check(panel > 20 and backWall > panel * 0.6,
               Format.toString("arcade indirect light: back wall %, near panel %", backWall, panel))

    // At the foot of the same wall, the open side of the arcade still supplies indirect light.
    camera.target.z -= 11
    let detail = expect gpu.createTarget({width: 640, height: 272})
    defer gpu.destroyTarget(detail)
    for 80
    {
        expect renderer.render(ref world, camera, detail, {})
    }

    let closeView = expect gpu.readTarget(detail)
    let seam      = meanRed(closeView, 303, 360, 173, 174)
    let wall      = meanRed(closeView, 303, 360, 165, 170)
    Swag.check(seam > wall * 0.35, Format.toString("Courtyard wall above the floor: seam %, wall %", seam, wall))
}

// The rough floor is lit at the same pose during a pan and after settling.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not TracedReflections.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("courtyard-porch.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.autoExposure.enabled = false
    renderer.settings.solarSky.enabled     = false
    expect renderer.setEnvironment(giSky(), GiSkyOptions)
    expect renderer.upload(ref scene)

    let target = expect gpu.createTarget({width: 320, height: 240})
    defer gpu.destroyTarget(target)
    for 49
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let start = camera.target.x
    for step in 1 to 40
    {
        camera.target.x = start - cast(f32, step) * 0.03
        expect renderer.render(ref world, camera, target, {})
    }

    let moving = expect gpu.readTarget(target)

    for 49
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let settled = expect gpu.readTarget(target)

    // A settled image still moves a little: the same wait without any change gives the noise.
    for 49
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let later = expect gpu.readTarget(target)
    renderer.settings.tracedReflections.enabled = false
    for 49
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let cached = expect gpu.readTarget(target)

    // The patch lies on the floor, away from moving silhouettes and the contact
    // shadows of the columns. It gets its broad reflections from the probes.
    var dark     = 0_u32
    var traceGap = 0_s32
    var noise    = 0_s32
    for y in 185 until 225
    {
        for x in 124 until 208
        {
            let before = cast(s32, moving.pixelColor(x, y).r)
            let after  = cast(s32, settled.pixelColor(x, y).r)
            traceGap += Math.abs(after - cast(s32, cached.pixelColor(x, y).r))
            noise    += Math.abs(after - cast(s32, later.pixelColor(x, y).r))
            if after - before > 4
            {
                dark += 1
            }
        }
    }

    Swag.check(dark < 34, Format.toString("Courtyard rough floor: % of 3360 pixels darkened by more than four levels", dark))
    let traceDifference = cast(f32, traceGap) / 3360
    let noiseLevel      = cast(f32, noise) / 3360
    Swag.check(traceDifference < noiseLevel + 0.3,
               Format.toString("Courtyard rough floor: mean difference of % levels with traced reflections off, % without a change", traceDifference, noiseLevel))
}
