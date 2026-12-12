#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Side of the rendered images: odd, so that the center pixel looks along the camera axis.
const GiSize = 17_u32

// Returns a rectangle of material `material` centered on `center`, spanning `u` and `v` from it
// both ways, facing along `v` cross `u`.
func giQuad(center, u, v: Vector3, material: u32)->Primitive
{
    var result: #returntype
    result.material = material
    let normal = v.cross(u).normalized()
    let corners: [4] Vector3 = [center - u - v, center + u - v, center + u + v, center - u + v]
    for corner in corners
    {
        result.positions.add(corner)
        result.normals.add(normal)
    }

    let indices: [6] u32 = [0, 2, 1, 0, 3, 2]
    result.indices.add(indices)
    return result
}

// A white rough dielectric floor of 20 meters at height zero, blended.
func blendedFloor()->Scene
{
    var result: #returntype
    var mesh:   Mesh
    mesh.primitives.add(giQuad({}, {10, 0, 0}, {0, 0, 10}, 0))
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1, alphaMode: .Blend})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A closed room of two meters a side, its floor at height zero: a white floor and back and front
// walls, a red wall at x = -1, a green wall at x = 1, and a ceiling that glows white with
// `glow` nits and reflects nothing. Every face looks inward; there is no light.
func cornellRoom(glow: f32)->Scene
{
    var result: #returntype
    var mesh:   Mesh
    mesh.primitives.add(giQuad({0, 0, 0}, {1, 0, 0}, {0, 0, 1}, 0))
    mesh.primitives.add(giQuad({0, 2, 0}, {0, 0, 1}, {1, 0, 0}, 3))
    mesh.primitives.add(giQuad({-1, 1, 0}, {0, 0, 1}, {0, 1, 0}, 1))
    mesh.primitives.add(giQuad({1, 1, 0}, {0, 1, 0}, {0, 0, 1}, 2))
    mesh.primitives.add(giQuad({0, 1, -1}, {0, 1, 0}, {1, 0, 0}, 0))
    mesh.primitives.add(giQuad({0, 1, 1}, {1, 0, 0}, {0, 1, 0}, 0))
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {0.8, 0.8, 0.8, 1}, metallic: 0, roughness: 1})
    result.materials.add(Material{baseColor: {0.8, 0.05, 0.05, 1}, metallic: 0, roughness: 1})
    result.materials.add(Material{baseColor: {0.05, 0.8, 0.05, 1}, metallic: 0, roughness: 1})
    result.materials.add(Material{baseColor: {0, 0, 0, 1}, metallic: 0, roughness: 1, emissive: {1, 1, 1}, emissiveStrength: glow})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A white ground of 20 meters and a red wall of two meters at x = 1 facing -X, open to the sky.
func redWallYard()->Scene
{
    var result: #returntype
    var mesh:   Mesh
    mesh.primitives.add(giQuad({}, {10, 0, 0}, {0, 0, 10}, 0))
    mesh.primitives.add(giQuad({1, 1, 0}, {0, 1, 0}, {0, 0, 2}, 1))
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {0.8, 0.8, 0.8, 1}, metallic: 0, roughness: 1})
    result.materials.add(Material{baseColor: {0.9, 0.05, 0.05, 1}, metallic: 0, roughness: 1})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A camera looking almost straight down at `target` from `distance` meters above it.
func giCamera(target: Vector3 = {}, distance: f32 = 5)->OrbitCamera
{
    var result: #returntype
    result.target      = target
    result.distance    = distance
    result.pitch       = Angle.fromDegrees(89)
    result.sceneRadius = 12
    return result
}

// A renderer without environment light or headlight, whose probe volume of `counts` probes
// `spacing` apart updates every probe each frame.
func giRenderer(gpu: IDevice, counts: [3] u32, spacing: f32)->Renderer fail
{
    var result = try Renderer.create(gpu)
    result.settings.screenSpace.enabled = false
    result.settings.toneMapper           = .Clamp
    result.settings.environmentIntensity = 0
    with ref result.settings.globalIllumination
    {
        .enabled      = true
        .probeCounts  = counts
        .probeSpacing = spacing
        .cascades     = 1
        .raysPerProbe = 64
        .rayBudget    = counts[0] * counts[1] * counts[2] * 64
    }

    return result
}

// The optional radiance cache is imported once, then its probe pass writes it in the frame graph.
#[Swag.TestTag("integration.renderer.vulkan.radiancecache")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu)
    {
        return
    }

    var scene = cornellRoom(5)
    var renderer = expect giRenderer(gpu, [4, 2, 4], 1)
    renderer.settings.screenSpace.enabled = true
    renderer.settings.tracedReflections.enabled = gpu.features().rayQuery
    renderer.settings.globalIllumination.useRadianceCache = true
    expect renderer.upload(ref scene)

    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    let camera = giCamera({}, 5)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    Swag.require(renderer.globalIllumination.cache.buffer.isValid())
    var cacheWriters: Array!{string}
    for pass in renderer.graph.passes where pass.live
    {
        for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount]
        {
            if access.usage == .StorageWrite and renderer.graph.resources[access.resource].name == "probe radiance cache"
            {
                cacheWriters.add(pass.name)
            }
        }
    }

    Swag.require(cacheWriters.contains("probe radiance cache"), "the frame graph includes the optional probe cache writer")
    if renderer.settings.tracedReflections.enabled
    {
        Swag.require(cacheWriters.contains("traced reflection trace"), "reflections write their hits to the shared cache")
        var cacheOrdered = false
        let cacheBuffer = renderer.globalIllumination.cache.buffer
        for pass, i in renderer.graph.passes where pass.live and pass.name == "traced reflection trace"
        {
            for barrier in renderer.graph.barriersBefore({cast(u32, i + 1)}) where barrier.resource == .Buffer and barrier.buffer.id == cacheBuffer.id
            {
                cacheOrdered = barrier.before == .ShaderWrite and barrier.after == .ShaderWrite
            }
        }

        Swag.require(cacheOrdered, "the frame graph orders probe and reflection writes to the cache")
    }
}

// Returns the linear value of `channel` of the pixel at `x`, `y`, decoded from sRGB.
func giLinear(image: Pixel.Image, x, y: s32, channel: u32 = 0)->f32
{
    let color = image.pixelColor(x, y)
    let value = channel == 0 ? color.r : channel == 1 ? color.g : color.b
    let code  = cast(f32, value) / 255
    return code <= 0.04045 ? code / 12.92 : Math.pow((code + 0.055) / 1.055, 2.4)
}

// Fills each tile with uniform irradiance 1.5 and distances far beyond its cell.
func fillProbes(gpu: IDevice, renderer: *Renderer, state: ProbeState, updates: u32 = 2)
{
    let gi     = ref renderer.globalIllumination
    let volume = ref gi.volume
    var data: Array!{u32}
    for index in volume.probeCount()
    {
        let grid = volume.gridOf(index)
        data.add([0, 0, 0, cast(u32, state)])
        data.add([cast #bit (u32, grid[0]), cast #bit (u32, grid[1]), cast #bit (u32, grid[2]), updates])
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
// ones give no light, and the floor falls back to the environment, black here. The volume is
// turned on after the upload, so the scene has no traced form, nothing is traced, and the probes
// keep what the test wrote.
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

    let scene    = blendedFloor()
    var renderer = expect giRenderer(gpu, [8, 12, 8], 1)
    renderer.settings.globalIllumination.enabled = false
    expect renderer.upload(scene)
    renderer.settings.globalIllumination.enabled = true
    var world: RenderWorld
    world.extract(scene)

    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    let center = cast(s32, GiSize / 2)

    // Fresh probes give no light.
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(renderer.globalIllumination.active)
    Swag.require(giLinear(expect gpu.readTarget(target), center, center) < 0.01)

    // A relocated probe has no valid atlas data. One complete update gives half coverage.
    fillProbes(gpu, ref renderer, .Pending, 0)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(giLinear(expect gpu.readTarget(target), center, center) < 0.01)

    fillProbes(gpu, ref renderer, .Active, 1)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let warming = giLinear(expect gpu.readTarget(target), center, center)
    Swag.require(Math.abs(warming - 0.75 / Math.ConstF32.Pi) < 0.02)

    fillProbes(gpu, ref renderer, .Active)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let lit = giLinear(expect gpu.readTarget(target), center, center)
    Swag.require(Math.abs(lit - 1.5 / Math.ConstF32.Pi) < 0.02, "the probes do not light the floor with their irradiance")

    fillProbes(gpu, ref renderer, .Inactive)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(giLinear(expect gpu.readTarget(target), center, center) < 0.01)
    Swag.require(device.stats().stateMismatches == 0)

    // The debug views: inactive probes are red spheres over the black floor; the atlases cover
    // the frame with what the test wrote.
    renderer.settings.globalIllumination.debugView = .Probes
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let spheres = expect gpu.readTarget(target)
    var red     = 0
    for y in GiSize
    {
        for x in GiSize
        {
            let color = spheres.pixelColor(cast(s32, x), cast(s32, y))
            if color.r > 64 and color.g < 16
            {
                red += 1
            }
        }
    }

    Swag.require(red > 0, "the debug view draws no probe")

    renderer.settings.globalIllumination.debugView = .IrradianceAtlas
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let atlas = giLinear(expect gpu.readTarget(target), center, center)
    Swag.require(Math.abs(atlas - 1.5 / Math.ConstF32.Pi) < 0.02, "the irradiance atlas view does not show the irradiance")

    renderer.settings.globalIllumination.debugView = .VisibilityAtlas
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(giLinear(expect gpu.readTarget(target), center, center) > 0.98, "the visibility atlas view does not show the distances")
    renderer.settings.globalIllumination.debugView = .None
    Swag.require(device.stats().stateMismatches == 0)

    // Turned off, the renderer frees the volume and shades as before.
    renderer.settings.globalIllumination.enabled = false
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(not renderer.globalIllumination.data.isValid())
}

// A closed room lit only by its glowing ceiling: the probes trace it, so the floor receives the
// light of the ceiling and of the walls, which tint the floor beside them. Without the glow, the
// room stays black. With the screen-space lighting, the screen's light replaces the probes' within
// its range rather than adding to it: the floor keeps about the same light.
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

    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)

    // Renders the room glowing with `glow` for `frames` frames, from 1.5 meters above its floor,
    // with the screen-space lighting when `screen`.
    func renderRoom(gpu: IDevice, target: TargetHandle, glow: f32, frames: u32, screen = false, hardwareBvh = false)->Pixel.Image fail
    {
        let scene    = cornellRoom(glow)
        var renderer = try giRenderer(gpu, [5, 6, 5], 0.5)
        renderer.settings.mode                         = .Raster
        renderer.settings.emissiveLights               = false
        renderer.settings.screenSpace.enabled         = screen
        renderer.settings.screenSpace.diffuse.enabled = screen
        renderer.settings.tracedReflections.enabled   = hardwareBvh
        try renderer.upload(scene)
        Swag.require(renderer.rayStructures.isBuilt() == hardwareBvh, "GI scene builds structures only for the hardware traversal case")
        // Build hardware structures at upload, then disable their only non-GI consumer. The GI
        // probe pass now compares ray queries with software traversal under the same settings.
        renderer.settings.tracedReflections.enabled = false
        var world: RenderWorld
        world.extract(scene)
        let camera = giCamera({0, 0, 0}, 1.5)
        for frames
        {
            try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        Swag.require(renderer.rayScene.instances.count == 6)
        Swag.require((renderer.rayScene.frame.structures[0] != 0) == hardwareBvh,
                     "probe GI follows the selected BVH traversal path")
        var tracedProbes = false
        for pass in renderer.graph.passes where pass.live and pass.name == "probe trace"
        {
            tracedProbes = true
        }

        Swag.require(tracedProbes, "the software BVH path updates probes through the probe trace pass")
        return try gpu.readTarget(target)
    }

    let center = cast(s32, GiSize / 2)
    let dark   = expect renderRoom(gpu, target, 0, 4)
    Swag.require(giLinear(dark, center, center) < 0.005, "the room without light is not black")

    let lit   = expect renderRoom(gpu, target, 0.5, 8)
    let floor = giLinear(lit, center, center)
    Swag.require(floor > 0.1, "the glowing ceiling does not light the floor through the probes")
    if gpu.features().rayQuery
    {
        let hardwareLit = expect renderRoom(gpu, target, 0.5, 8, hardwareBvh: true)
        let hardwareFloor = giLinear(hardwareLit, center, center)
        Swag.require(Math.abs(hardwareFloor - floor) < 0.05, "software BVH probe lighting diverges from ray-query lighting")
    }

    // The floor beside each colored wall takes its color: one side redder than green, the other
    // greener than red. The image's X axis runs along the world's X or against it, whatever the
    // camera's yaw; the sign only flips.
    let side  = 2
    let left  = giLinear(lit, side, center, 0) - giLinear(lit, side, center, 1)
    let right = giLinear(lit, cast(s32, GiSize) - 1 - side, center, 0) - giLinear(lit, cast(s32, GiSize) - 1 - side, center, 1)
    Swag.require(left * right < 0, "the colored walls do not bleed onto the floor")

    let screenDark = expect renderRoom(gpu, target, 0, 4, true)
    Swag.require(giLinear(screenDark, center, center) < 0.005, "the room without light is not black with the screen-space lighting")
    let screenLit = giLinear(expect renderRoom(gpu, target, 0.5, 8, true), center, center)
    Swag.require(screenLit > floor * 0.6 and screenLit < floor * 1.4, "the screen-space lighting does not take over from the probes")
    Swag.require(device.stats().stateMismatches == 0)
}

// The sun moves from overhead to low in the west and lights a red wall it grazed before: the red
// light the wall bounces onto the ground in front of it grows, and settles within a few frames.
// The state of explicit barriers is not checked here: the shadow passes of a lit frame already
// record one mismatch per frame without global illumination.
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

    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)

    let scene    = redWallYard()
    var renderer = expect giRenderer(gpu, [8, 8, 8], 1)
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let sun = world.addLight(Light{kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({}, {0.01, -1, 0}, {0, 0, 1}).inverted())

    // The ground half a meter before the wall, at the center of the image.
    let camera = giCamera({0.5, 0, 0}, 3)

    // Returns the red light of the ground that the probes add to the direct light, after `frames`.
    func bounced(gpu: IDevice, renderer: *Renderer, world: *RenderWorld, camera: OrbitCamera, target: TargetHandle, frames: u32)->f32 fail
    {
        for frames
        {
            try renderer.render(world, camera, target, {0, 0, 0, 1})
        }

        let center = cast(s32, GiSize / 2)
        let image  = try gpu.readTarget(target)
        // Average a patch of ground so one pixel's probe interpolation does not dominate
        // the measured response.
        var red = 0.0_f32
        for y in center - 2 to center + 2
        {
            for x in center - 2 to center + 2
            {
                red += giLinear(image, x, y, 0) - giLinear(image, x, y, 1)
            }
        }

        return red / 25
    }

    let overhead = expect bounced(gpu, ref renderer, ref world, camera, target, 6)

    // Low in the west, the sun shines along +X onto the face of the wall.
    world.setLightTransform(sun, Matrix4x4.createLookAt({}, {1, -0.4, 0}, {0, 1, 0}).inverted())
    let soon    = expect bounced(gpu, ref renderer, ref world, camera, target, 4)
    let settled = expect bounced(gpu, ref renderer, ref world, camera, target, 8)
    Swag.require(settled > overhead + 0.02, "the light the sunlit wall bounces does not reach the ground")
    Swag.require(Math.abs(soon - settled) < 0.25 * (settled - overhead), "the bounced light does not follow the sun within four frames")
}

// The sun moves from overhead to low in the west, while the ray budget updates each probe every
// sixth frame, as the default volume does: the red light the wall bounces onto the ground reaches
// nine tenths of its new value within 30 frames, and then stays steady from frame to frame.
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

    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)

    let scene    = redWallYard()
    var renderer = expect giRenderer(gpu, [8, 8, 8], 1)
    renderer.settings.globalIllumination.rayBudget = 8 * 8 * 8 * 64 / 6
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let sun    = world.addLight(Light{kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({}, {0.01, -1, 0}, {0, 0, 1}).inverted())
    let camera = giCamera({0.5, 0, 0}, 3)
    let center = cast(s32, GiSize / 2)

    // Returns the red light of the ground that the probes add to the direct light.
    func bounced(gpu: IDevice, renderer: *Renderer, world: *RenderWorld, camera: OrbitCamera, target: TargetHandle, center: s32)->f32 fail
    {
        try renderer.render(world, camera, target, {0, 0, 0, 1})
        // A block of pixels, so that the mean sees steps finer than one code of the target.
        let image  = try gpu.readTarget(target)
        var result: f32 = 0
        for y in center - 3 to center + 3
        {
            for x in center - 3 to center + 3
            {
                result += (giLinear(image, x, y, 0) - giLinear(image, x, y, 1)) / 49
            }
        }

        return result
    }

    var overhead: f32
    for 60
    {
        overhead = expect bounced(gpu, ref renderer, ref world, camera, target, center)
    }

    world.setLightTransform(sun, Matrix4x4.createLookAt({}, {1, -0.4, 0}, {0, 1, 0}).inverted())
    const Frames  = 120_u32
    const Settled = 30_u32
    var values: [Frames] f32
    for frame in Frames
    {
        values[frame] = expect bounced(gpu, ref renderer, ref world, camera, target, center)
    }

    // The settled light and its spread over the last frames.
    var settled: f32
    for frame in Frames - Settled until Frames
    {
        settled += values[frame] / Settled
    }

    var spread: f32
    for frame in Frames - Settled until Frames
    {
        spread = Math.max(spread, Math.abs(values[frame] - settled))
    }

    // The first frame from which the light stays within a tenth of the change from the settled light.
    let step = settled - overhead
    var reached = Frames
    for frame in Frames
    {
        if Math.abs(values[Frames - 1 - frame] - settled) > 0.1 * Math.abs(step)
        {
            break
        }

        reached = Frames - 1 - frame
    }

    Console.printf("probe convergence after a sun move: red bounce % to %, 90 percent after % frames, spread % of the change\n", overhead, settled, reached + 1, spread / step)
    Swag.require(step > 0.02, "the light the sunlit wall bounces does not reach the ground")
    Swag.require(reached + 1 <= 30, "the bounced light does not follow the sun within 30 frames")
    Swag.require(spread < 0.1 * step, "the bounced light flickers once settled")
}

// A probe layout of the timed room: probes along each axis, their spacing, rays per probe.
struct GiTimedLayout
{
    counts:  [3] u32
    spacing: f32
    rays:    u32
}

// Every pass of the probe volume is timed on the GPU, and the frame prints the median cost of each
// over the recent frames in the glowing room at 64x64, every probe updated each frame, against the
// same frame without the volume: 150 probes of 64 rays, then 1200 probes of 128 rays, the default.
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

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let scene  = cornellRoom(0.5)
    let camera = giCamera({0, 0, 0}, 1.5)

    const Names: [5] string = ["probe trace", "probe relocation", "probe irradiance", "probe distances", "forward"]
    const Layouts: [2] GiTimedLayout = [{[5, 6, 5], 0.5, 64}, {[10, 12, 10], 0.25, 128}]
    for layout in Layouts
    {
        let probes = layout.counts[0] * layout.counts[1] * layout.counts[2]
        var gpuMs: [2] f64
        for enabled in 2
        {
            var renderer = expect giRenderer(gpu, layout.counts, layout.spacing)
            renderer.settings.globalIllumination.enabled      = enabled == 1
            renderer.settings.globalIllumination.raysPerProbe = layout.rays
            renderer.settings.globalIllumination.rayBudget    = probes * layout.rays
            expect renderer.upload(scene)
            var world: RenderWorld
            world.extract(scene)
            for 16
            {
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            }

            let stats = renderer.frameStats()
            Swag.require(stats.gpuTimed and stats.passesMs <= stats.gpuMs)
            gpuMs[enabled] = stats.recentGpu.median
            if enabled
            {
                for name in Names
                {
                    var median: f64 = 0
                    for pass in stats.passes where pass.name == name
                    {
                        median = pass.recent.median
                    }

                    Swag.require(median > 0, "a pass of the probe volume is timed")
                    Console.printf("probe volume cost at 64x64, % probes of % rays: % median % ms\n", probes, layout.rays, name, median)
                }
            }
        }

        Console.printf("probe volume cost at 64x64, % probes of % rays: frame GPU median % ms without, % ms with\n", probes, layout.rays, gpuMs[0], gpuMs[1])
    }
}
