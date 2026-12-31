#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The fog pass samples the scene depth, reconstructs the medium along the camera rays, and
// scatters the headlight into pixels that have no surface.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.setQuality(.Low)
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.headlight = 30000
    renderer.settings.volumetricFog.enabled       = true
    renderer.settings.volumetricFog.density       = 0.18
    renderer.settings.volumetricFog.maxDistance   = 12
    renderer.settings.volumetricFog.noiseStrength = 0.4
    expect renderer.upload(ref scene)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)

    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let fogged = expect Prism.readTarget(gpu, target)
    renderer.settings.volumetricFog.enabled = false
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let clear = expect Prism.readTarget(gpu, target)

    var changed = false
    for y in 4 until 60 where not changed
    {
        for x in 4 until 92
        {
            if fogged.pixelColor(x, y).argb != clear.pixelColor(x, y).argb
            {
                changed = true
                break
            }
        }
    }

    Swag.require(changed, "volumetric scattering does not change the rendered frame")
    Swag.require(livePasses(ref renderer, "volumetric fog") == 0)
}

// A ground under one point light, in a medium the sky does not light.
func foggyLamp()->Scene
{
    var result:    #returntype
    var primitive: Primitive
    primitive.material = 0
    let corners: [4] Vector3 = [{-10, 0, -10}, {10, 0, -10}, {10, 0, 10}, {-10, 0, 10}]
    for corner in corners
    {
        primitive.positions.add(corner)
        primitive.normals.add({0, 1, 0})
    }

    let indices: [6] u32 = [0, 2, 1, 0, 3, 2]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {0.5, 0.5, 0.5, 1}, metallic: 0, roughness: 1})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    result.lights.add(Light{kind: .Point, intensity: 40, range: 8})
    var lamp = Node{light: 0, hasMatrix: true}
    lamp.matrix = Matrix4x4.createTranslation({0, 1.5, 0})
    result.nodes.add(#move lamp)
    result.roots.add(1)
    return result
}

// Renders the first frame of `scene` in a uniform medium where each cell scatters at most
// `localLights` local lights, and returns the linear red sum of the 9 by 9 pixels around the
// center of the odd-sized image.
func foggyGlow(gpu: IDevice, scene: *const Scene, localLights, slices: u32)->f32 fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference})
    renderer.settings.setQuality(.High)
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.toneMapper = .Clamp
    renderer.settings.environmentIntensity        = 0
    renderer.settings.volumetricFog.enabled       = true
    renderer.settings.volumetricFog.density       = 0.15
    renderer.settings.volumetricFog.heightFalloff = 0
    renderer.settings.volumetricFog.noiseStrength = 0
    renderer.settings.volumetricFog.ambient       = 0
    renderer.settings.volumetricFog.maxDistance   = 20
    renderer.settings.volumetricFog.localLights   = localLights
    renderer.settings.volumetricFog.slices        = slices
    try renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)

    var camera: OrbitCamera
    camera.target      = {0, 1.5, 0}
    camera.distance    = 6
    camera.pitch       = Angle.fromDegrees(10)
    camera.sceneRadius = 12
    let target = try gpu.createTarget({width: 65, height: 49})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(livePasses(ref renderer, "volumetric fog column depth") == 1)
    Swag.require(livePasses(ref renderer, "volumetric fog column reach") == (slices == 128 ? 1 : 0))
    let image = try Prism.readTarget(gpu, target)

    var result: f32
    for y in 20 until 29
    {
        for x in 28 until 37
        {
            let code = cast(f32, image.pixelColor(x, y).r) / 255
            result += code <= 0.04045 ? code / 12.92 : Math.pow((code + 0.055) / 1.055, 2.4)
        }
    }

    return result
}

// A point light scatters into the medium around it: the air near the lamp glows when the cells
// read the lights of their cluster, and stays dark when they read none.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var scene = foggyLamp()
    for slices in [64_u32, 128]
    {
        let dark = expect foggyGlow(gpu, ref scene, localLights: 0, slices: slices)
        let lit  = expect foggyGlow(gpu, ref scene, localLights: 8, slices: slices)
        Swag.require(lit > dark * 1.2, "a point light does not scatter into the volumetric fog")
    }

    // At equal projected area the disk approximation must not dim a
    // strip light according to its longest side.
    scene.lights[0] = Light{kind: .Rect, intensity: 1, width: 1, height: 1, twoSided: true, range: 8}
    let square = expect foggyGlow(gpu, ref scene, localLights: 8, slices: 64)
    scene.lights[0].width  = 4
    scene.lights[0].height = 0.25
    let strip = expect foggyGlow(gpu, ref scene, localLights: 8, slices: 64)
    Swag.require(square > 0 and Math.abs(strip - square) < 0.05 * square, "strip light loses energy in fog")
}

// A blended red square two units in front of the camera, with the sky behind it.
func foggyPane()->Scene
{
    var result:    #returntype
    var primitive: Primitive
    primitive.material = 0
    let corners: [4] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]
    for corner in corners
    {
        primitive.positions.add(corner)
        primitive.normals.add({0, 0, 1})
    }

    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    primitive.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {1, 0, 0, 0.9}, metallic: 0, roughness: 1, alphaMode: .Blend, doubleSided: true})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A blended surface takes the fog in front of it, not the fog of the distance behind it: a
// red pane near the camera stays red in a medium that turns the sky behind it grey.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let scene    = foggyPane()
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.setQuality(.Low)
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.autoExposure.enabled        = false
    renderer.settings.toneMapper                  = .Clamp
    renderer.settings.environmentIntensity        = 0
    renderer.settings.headlight                   = 3
    renderer.settings.solarSky.enabled            = false
    renderer.settings.volumetricFog.enabled       = true
    renderer.settings.volumetricFog.density       = 0.3
    renderer.settings.volumetricFog.heightFalloff = 0
    renderer.settings.volumetricFog.anisotropy    = 0
    renderer.settings.volumetricFog.ambient       = 0
    renderer.settings.volumetricFog.maxDistance   = 50
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)

    var camera: OrbitCamera
    camera.distance    = 2.5
    camera.sceneRadius = 30
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, target)
    let pane  = image.pixelColor(32, 24)
    let sky   = image.pixelColor(2, 2)
    Swag.require(sky.r > 8 and Math.abs(cast(s32, sky.r) - cast(s32, sky.g)) < 4, "the fog does not grey the sky")
    Swag.require(cast(s32, pane.r) > cast(s32, pane.g) + 40, "a blended surface takes the fog of the distance behind it")
    Swag.require(cast(s32, pane.g) + 16 < cast(s32, sky.g), "a blended surface takes the fog of the distance behind it")
}

// Renders `scene` in a uniform medium that ends `maxDistance` in front of the camera and goes on
// to `horizon`, and returns the green code of a sky pixel.
func foggySky(gpu: IDevice, scene: *const Scene, horizon: f32)->u8 fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference})
    renderer.settings.setQuality(.Medium)
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.autoExposure.enabled        = false
    renderer.settings.toneMapper                  = .Clamp
    renderer.settings.environmentIntensity        = 0
    renderer.settings.headlight                   = 3
    renderer.settings.solarSky.enabled            = false
    renderer.settings.volumetricFog.enabled       = true
    renderer.settings.volumetricFog.density       = 0.1
    renderer.settings.volumetricFog.heightFalloff = 0
    renderer.settings.volumetricFog.anisotropy    = 0
    renderer.settings.volumetricFog.ambient       = 0
    renderer.settings.volumetricFog.maxDistance   = 5
    renderer.settings.volumetricFog.horizon       = horizon
    try renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)

    var camera: OrbitCamera
    camera.distance    = 2.5
    camera.sceneRadius = 30
    let target = try gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = try Prism.readTarget(gpu, target)
    let probes = ref renderer.globalIllumination
    if probes.active and not probes.traceRayQuery
    {
        Swag.require(probes.traceVariant == .MaterialFactors)
    }
    if renderer.rayScene.frame.hasTop()
    {
        Swag.require(livePasses(ref renderer, "transparent indirect visibility") == 1)
        Swag.require(renderer.transparentVisibilityPipelines[cast(u32, Shading.TransparentVisibilityMode.Diffuse)].isValid())
    }

    return image.pixelColor(2, 2).g
}

// Past the volume, the medium goes on to the horizon: the sky behind a short volume takes the
// fog of the distance, and keeps the volume's own fog when the horizon ends it there.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let scene   = foggyPane()
    let ended   = expect foggySky(gpu, ref scene, 0)
    let distant = expect foggySky(gpu, ref scene, 200)
    Swag.require(ended > 4, "the volume does not fog the sky")
    Swag.require(cast(s32, distant) > cast(s32, ended) + 12, "the medium does not go on past the volume")
}

// Renders the first frame of `scene` without fog of its own, with `volumes` spheres of fog of
// radius two around the lamp, and returns the linear red sum of the 9 by 9 pixels around the
// center of the 64 by 48 image.
func foggySphere(gpu: IDevice, scene: *const Scene, volumes: u32)->f32 fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference})
    renderer.settings.setQuality(.High)
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.toneMapper = .Clamp
    renderer.settings.environmentIntensity        = 0
    renderer.settings.volumetricFog.enabled       = true
    renderer.settings.volumetricFog.density       = 0
    renderer.settings.volumetricFog.noiseStrength = 0
    renderer.settings.volumetricFog.ambient       = 0
    renderer.settings.volumetricFog.maxDistance   = 20
    try renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    for _ in volumes
    {
        let place = Matrix4x4.createScale({2, 2, 2}).multiplied(Matrix4x4.createTranslation({0, 1.5, 0}))
        let added = world.addFogVolume(FogVolume{shape: .Sphere, density: 0.3, edge: 0.2}, place)
        Swag.require(world.containsFogVolume(added))
    }

    var camera: OrbitCamera
    camera.target      = {0, 1.5, 0}
    camera.distance    = 6
    camera.pitch       = Angle.fromDegrees(10)
    camera.sceneRadius = 12
    let target = try gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = try Prism.readTarget(gpu, target)

    var result: f32
    for y in 20 until 29
    {
        for x in 28 until 37
        {
            let code = cast(f32, image.pixelColor(x, y).r) / 255
            result += code <= 0.04045 ? code / 12.92 : Math.pow((code + 0.055) / 1.055, 2.4)
        }
    }

    return result
}

// A fog volume adds its density where the fog has none: a sphere of fog around a lamp glows in
// air that stays clear without it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let scene = foggyLamp()
    let clear = expect foggySphere(gpu, ref scene, 0)
    let fog   = expect foggySphere(gpu, ref scene, 1)
    Swag.require(fog > clear * 1.2, "a fog volume does not add density to the volumetric fog")
}

// A ground under a sun straight above, in a medium the sky does not light.
func sunnyGround()->Scene
{
    var result = foggyLamp()
    result.lights[0] = Light{kind: .Directional, intensity: 3}
    let down = ref result.nodes[1]
    down.hasMatrix = false
    down.rotation  = Quaternion.fromAxisAngle({1, 0, 0}, Angle.fromDegrees(-90).radians)
    return result
}

// Renders the ground under a layer of fog, the surfaces dimmed by the layer or not, and returns
// the red code at the center of the image.
func layeredGround(gpu: IDevice, scene: *const Scene, dims: bool)->u8 fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference})
    renderer.settings.setQuality(.Medium)
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.autoExposure.enabled        = false
    renderer.settings.toneMapper                  = .Clamp
    renderer.settings.environmentIntensity        = 0
    renderer.settings.solarSky.enabled            = false
    renderer.settings.volumetricFog.enabled       = true
    renderer.settings.volumetricFog.density       = 0.4
    renderer.settings.volumetricFog.heightFalloff = 0.5
    renderer.settings.volumetricFog.noiseStrength = 0
    renderer.settings.volumetricFog.ambient       = 0
    renderer.settings.volumetricFog.dimsSunlight  = dims
    try renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)

    var camera: OrbitCamera
    camera.distance    = 3
    camera.pitch       = Angle.fromDegrees(60)
    camera.sceneRadius = 12
    let target = try gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = try Prism.readTarget(gpu, target)
    return image.pixelColor(32, 24).r
}

// With dimsSunlight, a ground under a layer of fog receives the sunlight the layer lets through:
// less than it does without.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    let scene  = sunnyGround()
    let bright = expect layeredGround(gpu, ref scene, false)
    let dimmed = expect layeredGround(gpu, ref scene, true)
    Swag.require(cast(s32, dimmed) + 10 < cast(s32, bright), "the fog does not dim the sunlight on surfaces")
}

// A descending segment must cross exactly the same two layers as the
// reversed segment. Test the integral inserted into both lighting paths.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    const Stage = #run testStage("measureHeights", """
        struct HeightPush
        {
            destination: u32
        }

        #[Swag.Shader.Compute(1)]
        func measureHeights(push: HeightPush)
        {
            const Medium: F32x3 = [0.1, 0, 0.5]
            let value: F32x4 = [heightOpticalDepth(Medium, 2, -1, 12), heightOpticalDepth(Medium, -10, 1, 12), heightOpticalDepth(Medium, 2, 0, 12),
                                heightOpticalDepth([0.1, 0, 0], 2, -1, 12)]
            Swag.Shader.store(imageAt!{.Rgba32F}(push.destination), [0, 0], value)
        }

        """, files: [SwagLightShadows])
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: Stage, name: "test.heightIntegral"}, pushConstantBytes: 4})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 1, height: 1, format: .Rgba32Float, storage: true}, [])
    defer gpu.destroyTexture(output)
    let destination = expect gpu.createStorageTextureDescriptor(output, 0)
    defer gpu.destroyDescriptor(destination)
    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(destination.index)
    commands.dispatch(1)
    commands.barrier(Barrier.ofTexture(output, .ShaderWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    let result   = expect Prism.readTexture(gpu, {output})
    let crossing = 1.0_f32 + 0.2 * (1 - Math.exp(-1.0_f32))
    requireTexel(result, 0, 0, {crossing, crossing, 1.2 * Math.exp(-1.0_f32), 1.2}, 0.00001)
}
