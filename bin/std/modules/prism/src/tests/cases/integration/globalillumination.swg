#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Side of the rendered images: odd, so that the center pixel looks along the camera axis.
const GiSize = 17_u32

// A white rough dielectric floor of 20 meters at height zero.
func whiteFloor()->Scene
{
    var result: #returntype
    var floor:  Primitive
    let corners: [4] Vector3 = [{-10, 0, -10}, {10, 0, -10}, {10, 0, 10}, {-10, 0, 10}]
    for corner in corners
    {
        floor.positions.add(corner)
        floor.normals.add({0, 1, 0})
    }

    let indices: [6] u32 = [0, 2, 1, 0, 3, 2]
    floor.indices.add(indices)
    var mesh: Mesh
    mesh.primitives.add(#move floor)
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A camera looking almost straight down at the origin, five meters above it.
func giCamera()->OrbitCamera
{
    var result: #returntype
    result.distance    = 5
    result.pitch       = Angle.fromDegrees(89)
    result.sceneRadius = 12
    return result
}

// A renderer without environment light or headlight, whose probe volume covers the floor.
func giRenderer(gpu: IDevice)->Renderer fail
{
    var result = try Renderer.create(gpu)
    result.settings.toneMapper           = .Clamp
    result.settings.environmentIntensity = 0
    with ref result.settings.globalIllumination
    {
        .enabled      = true
        .probeCounts  = [8, 12, 8]
        .cascades     = 1
        .raysPerProbe = 64
        .rayBudget    = 64 * 64
    }

    return result
}

// Returns the linear red value of the pixel at `x`, `y`, decoded from sRGB.
func giRed(image: Pixel.Image, x, y: s32)->f32
{
    let code = cast(f32, image.pixelColor(x, y).r) / 255
    return code <= 0.04045 ? code / 12.92 : Math.pow((code + 0.055) / 1.055, 2.4)
}

// Fills every probe of the volume of `renderer` by hand: in state `state`, updated once at its
// current place, with the uniform irradiance 1.5 and distances far beyond the cell.
func fillProbes(gpu: IDevice, renderer: *Renderer, state: ProbeState)
{
    let gi     = ref renderer.globalIllumination
    let volume = ref gi.volume
    var data: Array!{u32}
    for index in volume.probeCount()
    {
        let grid = volume.gridOf(index)
        data.add([0, 0, 0, cast(u32, state)])
        data.add([cast #bit (u32, grid[0]), cast #bit (u32, grid[1]), cast #bit (u32, grid[2]), 1])
    }

    assume gpu.writeBuffer(gi.data, 0, Swag.makeSlice(cast([*] const u8, data.toSlice().buffer), data.count * 4))

    // Half floats: 1.5 is 0x3E00, 64 is 0x5400 and 4096 is 0x6C00.
    let irradiance = volume.atlasSize(ProbeVolume.IrradianceTexels)
    var texels: Array!{u16}
    for irradiance.width * irradiance.height
    {
        texels.add([0x3E00, 0x3E00, 0x3E00, 0x3C00])
    }

    assume gpu.writeTexture({texture: gi.irradiance}, Swag.makeSlice(cast([*] const u8, texels.toSlice().buffer), texels.count * 2))

    let visibility = volume.atlasSize(ProbeVolume.VisibilityTexels)
    texels.clear()
    for visibility.width * visibility.height
    {
        texels.add([0x5400, 0x6C00])
    }

    assume gpu.writeTexture({texture: gi.visibility}, Swag.makeSlice(cast([*] const u8, texels.toSlice().buffer), texels.count * 2))
}

// Active probes of uniform irradiance E light a white Lambertian floor with E over pi; inactive
// ones give no light, and the floor falls back to the environment, black here.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let scene    = whiteFloor()
    var renderer = expect giRenderer(gpu)
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)

    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    let center = cast(s32, GiSize / 2)

    // Fresh probes give no light.
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(renderer.globalIllumination.active)
    Swag.require(giRed(expect gpu.readTarget(target), center, center) < 0.01)

    fillProbes(gpu, ref renderer, .Active)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let lit = giRed(expect gpu.readTarget(target), center, center)
    let dbg = expect gpu.readTarget(target)
    let px = dbg.pixelColor(center, center)
    Console.print("GI lit ", lit, " ", px.r, " ", px.g, " ", px.b, "\n")
    Swag.require(Math.abs(lit - 1.5 / Math.ConstF32.Pi) < 0.02, "the probes do not light the floor with their irradiance")

    fillProbes(gpu, ref renderer, .Inactive)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(giRed(expect gpu.readTarget(target), center, center) < 0.01)

    // Turned off, the renderer frees the volume and shades as before.
    renderer.settings.globalIllumination.enabled = false
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(not renderer.globalIllumination.data.isValid())
}
