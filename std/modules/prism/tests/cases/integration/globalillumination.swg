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
    var result = try Renderer.create(gpu, {quality: .Reference})
    result.settings.toneMapper           = .Clamp
    result.settings.environmentIntensity = 0
    result.settings.solarSky.enabled     = false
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

// Outside probes see a bright panorama. The two-sided walls must keep that
// light out even when the probe spacing is close to the room's radius.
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

    var scene = cornellRoom(0)
    for ref material in scene.materials
    {
        material.doubleSided = true
        material.ior         = 1
    }

    var renderer = expect giRenderer(gpu, [6, 6, 6], 0.85)
    renderer.settings.environmentIntensity = 1
    var sky = uniformEnvironment(4)
    expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                         irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    let camera = giCamera({}, 1.2)
    for _ in 24
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let pixel = (expect Prism.readTarget(gpu, target)).pixelColor(GiSize / 2, GiSize / 2)
    Console.printf("closed room under panorama % % %\n", pixel.r, pixel.g, pixel.b)
    Swag.require(pixel.r < 10 and pixel.g < 10 and pixel.b < 10, "outdoor probes light a sealed room")
}

// The black cloth sees only the glowing ceiling. An outside sky cannot light its sheen, even while the ceiling is lit.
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

    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    let camera = giCamera({}, 1.2)
    var pixels: [4] Pixel.Color
    for index in 4
    {
        let blue  = index >= 2
        var scene = cornellRoom(index == 0 ? 0 : 4)
        let sheen = blue ? Vector3{1, 1, 1} : Vector3{1, 0, 0}
        scene.materials[0] = Material{baseColor: {0, 0, 0, 1}, metallic: 0, roughness: 1, ior: 1,
                                      sheen: {color: sheen, roughness: 0.8}}
        if blue
        {
            scene.materials[3].emissive = {0, 0, 1}
        }

        var renderer = expect giRenderer(gpu, [6, 6, 6], 0.5)
        renderer.settings.emissiveLights       = false
        renderer.settings.environmentIntensity = index == 0 or index == 2 ? 1 : 0
        var sky = uniformEnvironment(1)
        if blue
        {
            let colors = cast([*] f32, sky.pixels.storage())
            for i in cast(u64, sky.width) * cast(u64, sky.height)
            {
                colors[i * 3 + 1] = 0
                colors[i * 3 + 2] = 0
            }
        }
        expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                             irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        for _ in 24
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        pixels[index] = (expect Prism.readTarget(gpu, target)).pixelColor(GiSize / 2, GiSize / 2)
    }

    Console.printf("cloth red under sky % and ceiling %\n", pixels[0].r, pixels[1].r)
    Swag.require(pixels[0].r < 5, "the sky lights the sheen through a closed ceiling")
    Swag.require(pixels[1].r > 20 and pixels[1].g < 5, "the sheen loses the indirect light from the ceiling")
    Console.printf("cloth under blue ceiling with red sky % % %, and without sky % % %\n",
                   pixels[2].r, pixels[2].g, pixels[2].b, pixels[3].r, pixels[3].g, pixels[3].b)
    Swag.require(pixels[2].b > 20 and pixels[3].b > 20, "the blue ceiling does not light the sheen")
    Swag.require(pixels[2].r <= pixels[3].r + 4 and Math.abs(cast(s32, pixels[2].b) - cast(s32, pixels[3].b)) <= 4,
                 "the red sky tints the cloth inside the closed room")
}

// An emitter outside a closed room lights its floor only when the ceiling transmits. The
// emitter is geometry, so there is no punctual light or environment for the probes to sample.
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

    var scene = cornellRoom(0)
    scene.materials[1] = scene.materials[0]
    scene.materials[2] = scene.materials[0]
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {1, 1, 1}, emissiveStrength: 1})
    scene.meshes[0].primitives.add(giQuad({0, 2.35, 0}, {0, 0, 1.5}, {1.5, 0, 0}, 4))

    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    let camera = giCamera({}, 1.2)
    var pixels: [2] Pixel.Color
    for transmission, index in [0_f32, 1_f32]
    {
        scene.materials[3] = Material{baseColor: {0.1, 0.9, 0.1, 1}, metallic: 0, roughness: 0, transmission: transmission}
        var renderer = expect giRenderer(gpu, [6, 6, 6], 0.5)
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        for _ in 24
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        pixels[index] = (expect Prism.readTarget(gpu, target)).pixelColor(GiSize / 2, GiSize / 2)
    }

    let opaque = pixels[0]
    let glass  = pixels[1]
    Console.printf("enclosed floor green, opaque % and glass % with red %\n", opaque.g, glass.g, glass.r)
    Swag.require(cast(s32, glass.g) > cast(s32, opaque.g) + 20 and
                 cast(s32, glass.g) > cast(s32, glass.r) + 20 and
                 glass.g < 250,
                 "the probes should see the emitter through the tinted ceiling")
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
        reportSkippedCase()
        return
    }

    var scene = cornellRoom(5)
    let glass = cast(u32, scene.materials.count)
    scene.materials.add({baseColor: {1, 0.125, 0.25, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    var pane: Array!{Primitive}
    pane.add(giQuad({0, 1.5, 0}, {0.5, 0, 0}, {0, 0, 0.5}, glass))
    placeMesh(ref scene, #move pane)
    var renderer = expect giRenderer(gpu, [4, 2, 4], 1)
    renderer.settings.screenSpace.enabled       = true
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
    Swag.require(renderer.globalIllumination.rayTintOffset == 2 * renderer.globalIllumination.volume.rayCapacity())
    var cacheWriters: Array!{string}
    var filteredBeforeBlend = false
    for pass in renderer.graph.passes where pass.live
    {
        for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount] where access.usage == .StorageWrite
        {
            let name = renderer.graph.resources[access.resource].name
            if pass.name == "probe radiance cache" and name == "probe rays"
            {
                filteredBeforeBlend = true
            }

            if name == "probe radiance cache"
            {
                cacheWriters.add(pass.name)
            }
        }
    }

    Swag.require(filteredBeforeBlend, "the cache pass writes the filtered probe results before the blend")
    Swag.require(cacheWriters.contains("probe radiance cache"), "the frame graph includes the optional probe cache writer")
    if renderer.settings.tracedReflections.enabled
    {
        Swag.require(cacheWriters.contains("traced reflection trace"), "reflections write their hits to the shared cache")
        var cacheOrdered = false
        let cacheBuffer  = renderer.globalIllumination.cache.buffer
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

const ClearProbeMoments = [0x5400_u16, 0x6C00_u16]

// Every tile has isotropic irradiance 1.5 and the supplied visibility moments. The defaults
// describe clear visibility. For the orbit test the even columns stay dark.
func fillProbes(gpu: IDevice, renderer: *Renderer, state: u32, updates: u32 = 2, alternateColumns = false, moments: [2] u16 = ClearProbeMoments, blockedChannels: u32 = 0, openColumn = Swag.U32.Max)
{
    let gi     = ref renderer.globalIllumination
    let volume = ref gi.volume
    let places = probeConstants(volume)
    var data: Array!{u32}
    for index in volume.probeCount()
    {
        let key = places.gridKey(index / places.storage.w, places.gridOf(index))
        data.add([0, 0, 0, state])
        data.add([key.x, key.y, key.z, updates])
        data.add([0, 0, 0, 0])
    }

    assume gpu.writeBuffer(gi.data, 0, Swag.makeSlice(cast([*] const u8, data.toSlice().buffer), data.count * 4))

    // Half floats: 1.5 is 0x3E00, 64 is 0x5400 and 4096 is 0x6C00.
    let irradiance = volume.atlasSize(ProbeVolume.IrradianceTexels)
    var texels: Array!{u16}
    let mapRows    = volume.atlasTiles().rows * (ProbeVolume.IrradianceTexels + 2)
    for pixel in irradiance.width * mapRows
    {
        let column     = (pixel % irradiance.width) / (ProbeVolume.IrradianceTexels + 2)
        let value: u16 = alternateColumns and column % 2 == 0 ? 0 : 0x3E00
        texels.add([value, value, value, 0x3C00])
    }

    texels.resize(irradiance.width * (irradiance.height - 2 * mapRows) * 4)
    for pixel in irradiance.width * mapRows
    {
        let local = texels[pixel * 4]
        for channel in 3
        {
            texels.add((blockedChannels & (1 << channel)) != 0 ? 0 : local)
        }

        texels.add(0)
    }

    texels.resize(irradiance.width * irradiance.height * 4)
    assume gpu.writeTexture({texture: gi.irradiance}, Swag.makeSlice(cast([*] const u8, texels.toSlice().buffer), texels.count * 2))

    let visibility = volume.atlasSize(ProbeVolume.VisibilityTexels)
    texels.clear()
    for pixel in visibility.width * visibility.height
    {
        let tile = (pixel % visibility.width) / (ProbeVolume.VisibilityTexels + 2)
        texels.add(tile % volume.counts[0] == openColumn ? ClearProbeMoments : moments)
    }

    assume gpu.writeTexture({texture: gi.visibility}, Swag.makeSlice(cast([*] const u8, texels.toSlice().buffer), texels.count * 2))
}

// An isotropic probe has the same irradiance in every direction. Orbiting a rough metal at
// constant elevation changes the reflection direction, but not the visible probes or the BRDF.
#[Swag.TestTag("integration.renderer.vulkan.probeorbit")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var scene        = blendedFloor()
    scene.materials[0].metallic = 1
    var renderer = expect giRenderer(gpu, [8, 8, 8], 1)
    renderer.settings.globalIllumination.enabled = false
    expect renderer.upload(ref scene)
    renderer.settings.globalIllumination.enabled = true
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    var camera = giCamera({0.5, 0, 0}, 0.6)
    camera.pitch = Angle.fromDegrees(45)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    fillProbes(gpu, ref renderer, Shading.ProbeActive, alternateColumns: true)
    let center    = cast(s32, GiSize / 2)
    var reference = 0_f32
    for step in 9
    {
        camera.yaw = Angle.fromDegrees(cast(f32, step) * 22.5 - 90)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let light = giLinear(expect Prism.readTarget(gpu, target), center, center)
        if step == 0
        {
            reference = light
        }

        Swag.require(light > 0.02 and Math.abs(light - reference) < 0.006, "the orbit changed the probes lighting the same metal surface")
    }

    // Occluding one sky channel leaves local light in the other channels intact.
    let clear = expect Prism.readTarget(gpu, target)
    for channel in [0_u32, 2_u32]
    {
        fillProbes(gpu, ref renderer, Shading.ProbeActive, alternateColumns: true, blockedChannels: 1 << channel)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let mixed = expect Prism.readTarget(gpu, target)
        let local = 2 - channel
        Swag.require(giLinear(mixed, center, center, channel) < giLinear(clear, center, center, channel) * 0.05)
        Swag.require(Math.abs(giLinear(mixed, center, center, local) - giLinear(clear, center, center, local)) < 0.006)
    }

    // A fully occluded sky contributes nothing to the reflected lobe.
    fillProbes(gpu, ref renderer, Shading.ProbeActive, alternateColumns: true, blockedChannels: 7)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let blocked = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Swag.require(blocked < reference * 0.05, "a blocked reflection sees the diffuse hemisphere's sky")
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
        reportSkippedCase()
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
    Swag.require(giLinear(expect Prism.readTarget(gpu, target), center, center) < 0.01)

    // A relocated probe has no valid atlas data. One complete update gives half coverage.
    fillProbes(gpu, ref renderer, Shading.ProbePending, 0)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(giLinear(expect Prism.readTarget(gpu, target), center, center) < 0.01)

    fillProbes(gpu, ref renderer, Shading.ProbeActive, 1)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let warming = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Swag.require(Math.abs(warming - 0.75 / Math.ConstF32.Pi) < 0.02)

    fillProbes(gpu, ref renderer, Shading.ProbeActive)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let lit = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Swag.require(Math.abs(lit - 1.5 / Math.ConstF32.Pi) < 0.02, "the probes do not light the floor with their irradiance")

    // Blocking the sky in the reflection leaves the diffuse hemisphere intact.
    fillProbes(gpu, ref renderer, Shading.ProbeActive, blockedChannels: 7)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let diffuse = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Swag.require(Math.abs(diffuse - lit) < 0.025, "specular sky visibility changed the diffuse irradiance")

    // The receiver lies midway between probes in X and Z. A small nonzero variance keeps the
    // visibility weights positive, but the near depth blocks almost all of the irradiance.
    fillProbes(gpu, ref renderer, Shading.ProbeActive, moments: [0, 0x2400])
    expect renderer.render(ref world, giCamera({0.5, 0, 0.5}), target, {0, 0, 0, 1})
    let hidden = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Swag.require(hidden < lit * 0.05, "weight normalization restores light from obscured probes")

    // The few probes with a clear view can still light the receiver. The
    // others lie behind the wall and carry no evidence of a darker surface.
    fillProbes(gpu, ref renderer, Shading.ProbeActive, moments: [0, 0x2400], openColumn: 1)
    expect renderer.render(ref world, giCamera({0.25, 0, 0.5}), target, {0, 0, 0, 1})
    let partiallyOpen = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Swag.check(partiallyOpen > lit * 0.85, Format.toString("Diffuse floor with a clear probe in a partially occluded cell: % of %", partiallyOpen, lit))

    // At a beam edge, two rays in seven miss and five hit at the origin. In cell units
    // their mean is 0.5 and their mean square is 0.875. The wide spread must not open
    // a path to the sky for a receiver farther away than the beam.
    fillProbes(gpu, ref renderer, Shading.ProbeActive, moments: [0x3800, 0x3B00])
    expect renderer.render(ref world, giCamera({0.5, 0, 0.5}), target, {0, 0, 0, 1})
    let edge = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Swag.require(edge < lit * 0.05, "mixed sky and beam distances leak light through the beam")

    fillProbes(gpu, ref renderer, Shading.ProbeInactive)
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(giLinear(expect Prism.readTarget(gpu, target), center, center) < 0.01)
    Swag.require(device.stats().stateMismatches == 0)

    // The debug views: inactive probes are red spheres over the black floor; the atlases cover
    // the frame with what the test wrote.
    renderer.settings.globalIllumination.debugView = .Probes
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    let spheres = expect Prism.readTarget(gpu, target)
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
    let atlas = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Swag.require(Math.abs(atlas - 1.5 / Math.ConstF32.Pi) < 0.02, "the irradiance atlas view does not show the irradiance")

    renderer.settings.globalIllumination.debugView = .VisibilityAtlas
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(giLinear(expect Prism.readTarget(gpu, target), center, center) > 0.98, "the visibility atlas view does not show the distances")
    renderer.settings.globalIllumination.debugView = .None
    Swag.require(device.stats().stateMismatches == 0)

    // Turned off, the renderer frees the volume and shades as before.
    renderer.settings.globalIllumination.enabled = false
    expect renderer.render(ref world, giCamera(), target, {0, 0, 0, 1})
    Swag.require(not renderer.globalIllumination.data.isValid())
}

// The same probe irradiance falls on a red wall and a black wall. The screen-space bounce from
// the wall must retain the color of its diffuse reflectance. No rays update the test's probes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or
       not ScreenSpaceLighting.supports(gpu.features()) or
       gpu.features().maxColorImages < 3
    {
        return
    }

    var scene: Scene
    var mesh:  Mesh
    mesh.primitives.add(giQuad({}, {1.5, 0, 0}, {0, 0, 1.5}, 0))
    mesh.primitives.add(giQuad({0, 0.6, -0.5}, {0, 0.6, 0}, {1.2, 0, 0}, 1))
    scene.meshes.add(#move mesh)
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, metallic: 0, roughness: 1})
    scene.materials.add(Material{baseColor: {1, 0, 0, 1}, metallic: 0, roughness: 1})
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)
    var camera = giCamera({0, 0.25, -0.25}, 2.4)
    camera.pitch = Angle.fromDegrees(35)
    let target = expect gpu.createTarget({width: 65, height: 49})
    defer gpu.destroyTarget(target)

    var red, green: [2] f32
    for variant in 2
    {
        if variant == 1
        {
            scene.materials[1].baseColor = {0, 0, 0, 1}
        }

        var renderer = expect giRenderer(gpu, [8, 8, 8], 1)
        renderer.settings.globalIllumination.enabled     = false
        renderer.settings.screenSpace.enabled            = true
        renderer.settings.screenSpace.diffuse.enabled    = true
        renderer.settings.screenSpace.diffuse.resolution = .Full
        renderer.settings.screenSpace.debugView          = .IndirectDiffuse
        expect renderer.upload(ref scene)
        renderer.settings.globalIllumination.enabled = true
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        fillProbes(gpu, ref renderer, Shading.ProbeActive)
        for _ in 12
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let image = expect Prism.readTarget(gpu, target)
        for y in 49
        {
            for x in 65
            {
                red[variant]   += giLinear(image, cast(s32, x), cast(s32, y))
                green[variant] += giLinear(image, cast(s32, x), cast(s32, y), 1)
            }
        }
    }

    Console.printf("screen diffuse from red wall % %, from black wall % %\n", red[0], green[0], red[1], green[1])
    Swag.require(red[0] > 1 and green[0] < red[0] * 0.1 and red[1] < red[0] * 0.1,
                 "screen-space probe bounce carries the hit material's diffuse reflectance")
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
        reportSkippedCase()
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
        renderer.settings.emissiveLights              = false
        renderer.settings.screenSpace.enabled         = screen
        renderer.settings.screenSpace.diffuse.enabled = screen
        renderer.settings.tracedReflections.enabled   = hardwareBvh
        try renderer.upload(scene)
        let supported = gpu.features().rayQuery and RayTracingScene.isSupported(gpu)
        Swag.require(renderer.rayStructures.isBuilt() == supported, "a scene with probes builds the structures wherever the device has ray queries")

        // Both cases then use the same settings, so that only the traversal of the probes differs.
        renderer.settings.tracedReflections.enabled = false
        renderer.probeRayQueries                    = hardwareBvh
        var world: RenderWorld
        world.extract(scene)
        let camera = giCamera({0, 0, 0}, 1.5)
        for _ in frames
        {
            try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        Swag.require(renderer.rayScene.placedCount() == 6)
        Swag.require(renderer.rayScene.frame.hasTop() == supported)
        Swag.require(renderer.globalIllumination.traceRayQuery == hardwareBvh, "probe GI follows the selected BVH traversal path")
        var tracedProbes, readTop: bool
        let traceName = hardwareBvh ? "probe trace (hardware)" : "probe trace"
        for pass in renderer.graph.passes where pass.live and pass.name == traceName
        {
            tracedProbes = true
            for access in renderer.graph.accesses[pass.firstAccess until pass.firstAccess + pass.accessCount]
            {
                readTop = readTop or access.usage == .AccelerationRead
            }
        }

        Swag.require(tracedProbes and readTop == hardwareBvh, "the probe trace reads the selected acceleration structure")
        return try Prism.readTarget(gpu, target)
    }

    let center = cast(s32, GiSize / 2)
    let dark   = expect renderRoom(gpu, target, 0, 4)
    Swag.require(giLinear(dark, center, center) < 0.005, "the room without light is not black")

    let lit   = expect renderRoom(gpu, target, 0.5, 8)
    let floor = giLinear(lit, center, center)
    Swag.require(floor > 0.1, "the glowing ceiling does not light the floor through the probes")
    if gpu.features().rayQuery
    {
        let hardwareLit   = expect renderRoom(gpu, target, 0.5, 8, hardwareBvh: true)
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

// Returning the probe resources to graphics must preserve the lighting across frames.
#[Swag.TestTag("integration.renderer.vulkan.probequeue")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().asyncCompute or
       not GlobalIllumination.isSupported(gpu) or
       not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    var scene = cornellRoom(0.5)
    let texels: [8] u8 = [240, 196, 128, 255, 104, 170, 212, 255]
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, texels))
    scene.textures.add(Texture{image: 0})
    scene.materials[0].setTexture(.BaseColor, {texture: 0})
    let camera = giCamera({0, 0, 0}, 1.5)
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)

    func renderScene(gpu: IDevice, scene: *const Scene, camera: OrbitCamera, target: TargetHandle, queue: QueueKind, hardwareBvh: bool)->Pixel.Image fail
    {
        var renderer = try giRenderer(gpu, [5, 6, 5], 0.5)
        renderer.settings.emissiveLights                  = false
        renderer.settings.screenSpace.enabled             = true
        renderer.settings.screenSpace.occlusion.enabled   = false
        renderer.settings.screenSpace.reflections.enabled = false
        renderer.settings.screenSpace.diffuse.enabled     = false
        renderer.settings.tracedReflections.enabled       = hardwareBvh
        try renderer.upload(scene)
        renderer.settings.tracedReflections.enabled = false
        renderer.probeRayQueries                    = hardwareBvh
        var world: RenderWorld
        world.extract(scene)
        for _ in 8
        {
            try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let traceName = hardwareBvh ? "probe trace (hardware)" : "probe trace"
        var geometry, traced, blended, handoff: bool
        for pass in renderer.graph.passes where pass.live
        {
            switch pass.name
            {
            case "g-buffer":
                geometry = true
                Swag.require(pass.queue == .Graphics)

            case "probe trace", "probe trace (hardware)":
                traced = pass.name == traceName
                Swag.require(pass.queue == queue)

            case "probe irradiance":
                blended = true
                Swag.require(pass.queue == queue)
                Swag.require(not geometry)

            case "probe graphics handoff":
                handoff = true
                Swag.require(geometry and pass.queue == .Graphics)
            }
        }

        Swag.require(geometry and traced and blended and handoff == (queue == .Compute))
        return try Prism.readTarget(gpu, target)
    }

    let paths = gpu.features().rayQuery ? 2 : 1
    for path in paths
    {
        let hardwareBvh = path != 0
        let compute     = expect renderScene(gpu, ref scene, camera, target, .Compute, hardwareBvh)
        Gpu.Diagnostics.setAsyncCompute(device, false)
        defer Gpu.Diagnostics.setAsyncCompute(device, true)
        let graphics = expect renderScene(gpu, ref scene, camera, target, .Graphics, hardwareBvh)
        Swag.require(compute.pixels.toSlice() == graphics.pixels.toSlice(),
                     "asynchronous probe updates changed the image")
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// A double-sided partition lies exactly on a plane of the probe grid. A point light is on the
// other side. The probes must move off the partition before collecting light from either room.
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

    var scene: Scene
    var mesh:  Mesh
    mesh.primitives.add(giQuad({0, 0, 0}, {2, 0, 0}, {0, 0, 1}, 0))
    mesh.primitives.add(giQuad({0, 2, 0}, {0, 0, 1}, {2, 0, 0}, 0))
    mesh.primitives.add(giQuad({0, 1, -1}, {0, 1, 0}, {2, 0, 0}, 0))
    mesh.primitives.add(giQuad({0, 1, 1}, {2, 0, 0}, {0, 1, 0}, 0))
    mesh.primitives.add(giQuad({-2, 1, 0}, {0, 0, 1}, {0, 1, 0}, 0))
    mesh.primitives.add(giQuad({2, 1, 0}, {0, 1, 0}, {0, 0, 1}, 0))
    mesh.primitives.add(giQuad({0, 1, 0}, {0, 0, 1.125}, {0, 1.125, 0}, 0))
    scene.meshes.add(#move mesh)
    scene.materials.add(Material{baseColor: {0.72, 0.72, 0.72, 1}, metallic: 0, roughness: 1, doubleSided: true})
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)

    var renderer = expect giRenderer(gpu, [8, 6, 8], 1)
    renderer.settings.shadows.enabled = true
    renderer.settings.exposure.scale  = 0.21
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    discard world.addLight(Light{kind: .Point, intensity: 20}, Matrix4x4.createTranslation({-1.05, 1.5, 0}))
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.target      = {0.58, 0.85, -0.5}
    camera.distance    = 1.56
    camera.yaw         = Angle.fromDegrees(34)
    camera.pitch       = Angle.fromDegrees(7)
    camera.verticalFov = Angle.fromDegrees(43)
    camera.sceneRadius = 5
    for _ in 32
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let center   = cast(s32, GiSize / 2)
    let isolated = giLinear(expect Prism.readTarget(gpu, target), center, center)
    camera.target.x = -camera.target.x
    camera.yaw      = Angle.fromDegrees(-34)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let lit = giLinear(expect Prism.readTarget(gpu, target), center, center)
    Console.printf("coplanar probe partition: isolated %, lit %\n", isolated, lit)
    Swag.require(lit > 0.1 and isolated < 0.005, "a probe centered on a thin wall leaks light into the isolated room")
}

// A morphed panel slides out of the lit room. Its bind positions span the room and would
// still block the ceiling light in the persistent probe volume.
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

    var scene    = cornellRoom(0.5)
    let material = cast(u32, scene.materials.count)
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, metallic: 0, roughness: 1, doubleSided: true})
    var panel = giQuad({0, 1.1, 0}, {1, 0, 0}, {0, 0, 1}, material)
    var targetOffset: MorphTarget
    for _ in panel.positions.count
    {
        targetOffset.positions.add(Vector3{3, 0, 0})
    }

    panel.targets.add(#move targetOffset)
    var mesh: Mesh
    mesh.primitives.add(#move panel)
    mesh.weights.add(1.0)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 1})
    scene.roots.add(1)

    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    let camera = giCamera({}, 0.8)
    let paths  = gpu.features().rayQuery ? 2 : 1
    for path in paths
    {
        var renderer = expect giRenderer(gpu, [5, 6, 5], 0.5)
        renderer.settings.tracedReflections.enabled = path == 1
        expect renderer.upload(ref scene)
        renderer.settings.tracedReflections.enabled = false
        for _ in 24
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let image  = expect Prism.readTarget(gpu, target)
        let center = cast(s32, GiSize / 2)
        let floor  = giLinear(image, center, center)
        Swag.require(floor > 0.1, Format.toString("the morphed panel's bind geometry blocks the probes on path %, floor %", path, floor))
    }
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
        reportSkippedCase()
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
        for _ in frames
        {
            try renderer.render(world, camera, target, {0, 0, 0, 1})
        }

        let center = cast(s32, GiSize / 2)
        let image  = try Prism.readTarget(gpu, target)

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

    checkSunMove(gpu, GiSize, .Off)
    if gpu.features().rayQuery
    {
        // Keep the receiver still. The light on the ground
        // changes, so reprojection speed cannot signal the transition.
        checkSunMove(gpu, 97, .Adaptive)
    }
}

func checkSunMove(gpu: IDevice, size: u32, mode: FinalGatherMode)
{
    let target = expect gpu.createTarget({width: size, height: size})
    defer gpu.destroyTarget(target)
    let scene    = redWallYard()
    var renderer = expect giRenderer(gpu, [8, 8, 8], 1)
    renderer.settings.globalIllumination.rayBudget = 8 * 8 * 8 * 64 / 6
    if mode == .Adaptive
    {
        renderer.settings.screenSpace.enabled             = true
        renderer.settings.screenSpace.diffuse.enabled     = true
        renderer.settings.screenSpace.diffuse.finalGather = mode
        renderer.settings.screenSpace.temporal.blend      = 0.05
    }

    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let sun    = world.addLight(Light{kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({}, {0.01, -1, 0}, {0, 0, 1}).inverted())
    let camera = giCamera({0.5, 0, 0}, 3)
    let center = cast(s32, size / 2)

    // Returns the red light of the ground that the probes add to the direct light.
    func bounced(gpu: IDevice, renderer: *Renderer, world: *RenderWorld, camera: OrbitCamera, target: TargetHandle, center: s32)->f32 fail
    {
        try renderer.render(world, camera, target, {0, 0, 0, 1})

        // A block of pixels, so that the mean sees steps finer than one code of the target.
        let image       = try Prism.readTarget(gpu, target)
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
    for _ in 60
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
    let step    = settled - overhead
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

// Returns the words of the probe data of the volume of `renderer`.
func probeWords(gpu: IDevice, renderer: *Renderer)->Array!{u32}
{
    let gi     = ref renderer.globalIllumination
    let floats = readFloats(gpu, gi.data, 0, cast(u64, gi.volume.storageCount()) * 12)
    var result: #returntype
    for value in floats
    {
        result.add(cast #bit (u32, value))
    }

    return result
}

// A probe in the reserved atlas space keeps its lighting across a short reversal.
// Geometry edits discard this parked history before a later return can sample it.
#[Swag.TestTag("integration.renderer.vulkan.proberesidency")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:   IDevice = device
    let scene = redWallYard()
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect giRenderer(gpu, [8, 8, 8], 0)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)

    let start = giCamera({-4, 0, 0}, 5)
    for _ in 6
    {
        expect renderer.render(ref world, start, target, {0, 0, 0, 1})
    }

    let volume = renderer.globalIllumination.volume
    let origin = volume.origins[0][0]

    // The second row still returns if the grid settles a cell off its start.
    let row    = origin + 1
    let key    = cast #bit (u32, row) ^ (volume.level << 24)
    let before = probeWords(gpu, ref renderer)
    var slot   = Swag.U32.Max
    for index in volume.storageCount()
    {
        let word = index * 12
        if before[word + 4] == key and before[word + 7] >= 2
        {
            slot = word
            break
        }
    }

    Swag.require(slot != Swag.U32.Max, "the leading row contains no converged probes")
    var away = start
    away.target.x += 4 * volume.spacing[0]
    expect renderer.render(ref world, away, target, {0, 0, 0, 1})
    Swag.require(renderer.globalIllumination.volume.origins[0][0] > row)
    let parked = probeWords(gpu, ref renderer)
    Swag.require(parked[slot + 4] == key and parked[slot + 7] == before[slot + 7])

    expect renderer.render(ref world, start, target, {0, 0, 0, 1})
    Swag.require(renderer.globalIllumination.volume.origins[0][0] <= row)
    let returned = probeWords(gpu, ref renderer)
    Swag.require(returned[slot + 4] == key and returned[slot + 7] > parked[slot + 7])

    expect renderer.render(ref world, away, target, {0, 0, 0, 1})
    world.setTransform(world.instanceOf(0), Matrix4x4.createTranslation({0, 0.3, 0}))
    expect renderer.render(ref world, away, target, {0, 0, 0, 1})
    let edited = probeWords(gpu, ref renderer)
    Swag.require(edited[slot + 3] == Shading.ProbeFresh, "a geometry edit kept an out-of-view probe alive")
}

// A probe in empty space reuses its placement across frames. Raising the floor to within
// its cell invalidates that placement and the probe starts accumulating light there.
#[Swag.TestTag("integration.renderer.vulkan.probeplacement")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:   IDevice = device
    let scene = redWallYard()
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect giRenderer(gpu, [8, 8, 8], 1)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    var camera        = giCamera({}, 2)
    let grid: Shading.S32x3 = [-1, 3, 0]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let index = renderer.globalIllumination.constants.indexAt(0, grid)
    let first = probeWords(gpu, ref renderer)
    let stamp = first[index * 12 + 8]
    Swag.require(first[index * 12 + 3] == Shading.ProbeInactive and stamp != 0)
    camera.orbit(Angle.fromDegrees(15), Angle.fromDegrees(-2))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let orbit = probeWords(gpu, ref renderer)
    Swag.require(orbit[index * 12 + 8] == stamp)

    world.setTransform(world.instanceOf(0), Matrix4x4.createTranslation({0, 2.4, 0}))
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let moved = probeWords(gpu, ref renderer)
    Swag.require(Swag.vecAll(renderer.globalIllumination.constants.gridOf(index) == grid))
    Swag.require(moved[index * 12 + 3] == Shading.ProbeActive and moved[index * 12 + 7] >= 1)
}

// Returns what the schedule pass reads of every probe of a volume, from the probe data `words`.
func scheduleStatus(words: Array!{u32}, constants: *const Shading.ProbeConstants)->Array!{ProbeStatus}
{
    var result: #returntype
    for index in constants.storage.w * constants.counts.w
    {
        let base   = cast(u64, index) * 12
        let key    = constants.gridKey(index / constants.storage.w, constants.gridOf(index))
        let state  = words[base + 3]
        let isHere = words[base + 4] == key.x and words[base + 5] == key.y and words[base + 6] == key.z
        result.add(ProbeStatus{current: isHere and state != Shading.ProbeFresh, state: state, updates: words[base + 7], excess: cast #bit (f32, words[base + 10])})
    }

    return result
}

// The schedule of a frame, and what it read of every probe.
struct GiSchedule
{
    using batch: ProbeBatch
    status:      Array!{ProbeStatus}
}

// Returns the schedule the last frame of `renderer` listed.
func readSchedule(gpu: IDevice, renderer: *Renderer)->GiSchedule
{
    let gi     = ref renderer.globalIllumination
    let probes = gi.volume.probeCount()
    let texels = Shading.ProbeScheduleHeader + cast(u64, (probes + 3) / 4)
    let floats = readFloats(gpu, gi.schedule, 0, texels * 4)
    return {batch: readBatch(Swag.makeSlice(cast([*] const Shading.U32x4, floats.toSlice().buffer), texels), probes)}
}

// Renders one frame of `world` and returns the schedule it listed, checked against the
// rule from the probe data and the cursors the previous frame left.
func scheduledFrame(gpu: IDevice, renderer: *Renderer, world: *RenderWorld, camera: OrbitCamera, target: TargetHandle)->GiSchedule
{
    // Before the first frame, the volume holds nothing: every probe is fresh.
    let prepared = renderer.globalIllumination.data.isValid()
    var cursors: [3] u32
    var words:   Array!{u32}
    if prepared
    {
        cursors = readSchedule(gpu, renderer).cursors
        words   = probeWords(gpu, renderer)
    }

    expect renderer.render(world, camera, target, {0, 0, 0, 1})
    if not prepared
    {
        words.resize(cast(u64, renderer.globalIllumination.volume.probeCount()) * 12)
    }

    // The status on the grid of the frame, which the camera may have moved.
    var result = readSchedule(gpu, renderer)
    let gi = ref renderer.globalIllumination
    result.status = scheduleStatus(words, ref gi.constants)
    let expected = expectedSchedule(ref gi.volume, result.status.toSlice(), cursors)
    result.batch.requireSame(ref expected)
    return result
}

// Small injected limits let the real scheduler cross its dispatch boundaries on an ordinary
// device. Full updates and fixed rays have independent limits and advance through the grid.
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

    const GroupsX = 5_u32
    const GroupsY = 7_u32
    const Counts  = [4_u32, 4, 4]
    const Probes  = Counts[0] * Counts[1] * Counts[2]
    Gpu.Diagnostics.setDispatchGroupLimit(device, GroupsX, GroupsY)
    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)
    let scene    = redWallYard()
    var renderer = expect giRenderer(gpu, Counts, 1)
    renderer.settings.globalIllumination.raysPerProbe     = 64
    renderer.settings.globalIllumination.rayBudget        = Probes * 64
    renderer.settings.globalIllumination.useRadianceCache = false
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let camera = giCamera({0.5, 0, 0}, 3)

    var served: Array!{bool}
    served.resize(Probes)
    var remaining = Probes
    for frame in (Probes + GroupsX - 1) / GroupsX
    {
        let batch = scheduledFrame(gpu, ref renderer, ref world, camera, target)
        for probe in batch.full where not batch.status[probe].current
        {
            Swag.require(not served[probe])
            served[probe] = true
            remaining     -= 1
        }

        Swag.require(batch.full.count <= GroupsX, "the blend dispatch exceeded its group limit")
        if frame == 0
        {
            Swag.require(batch.full.count == GroupsX, "the first blend dispatch left available room unused")
        }
    }

    Swag.require(remaining == 0, "the group limit starved a fresh probe")
    fillProbes(gpu, ref renderer, Shading.ProbeInactive, 0)
    let dormant = scheduledFrame(gpu, ref renderer, ref world, camera, target)
    Swag.require(dormant.full.isEmpty() and dormant.partial.count == GroupsY, "the fixed-ray trace exceeded its group limit")

    var cacheRenderer = expect giRenderer(gpu, Counts, 1)
    cacheRenderer.settings.globalIllumination.raysPerProbe     = 64
    cacheRenderer.settings.globalIllumination.rayBudget        = Probes * 64
    cacheRenderer.settings.globalIllumination.useRadianceCache = true
    expect cacheRenderer.upload(scene)
    let cached = scheduledFrame(gpu, ref cacheRenderer, ref world, camera, target)
    Swag.require(cacheRenderer.globalIllumination.volume.rayCapacity() == GroupsX * 64,
                 "the cache dispatch exceeded its group limit")
    Swag.require(cached.full.count == GroupsX)
}

// The schedule pass lists the probes of each frame by priority within the ray budget, as the CPU
// statement of the rule does from the same probe data. Every probe starts fresh and is served once
// in the first round; then the inactive probes, high above the yard and under its ground, trace
// their fixed rays only and cost those, so that a frame serves more probes than the slots of its
// budget; and a plane of probes entering the volume as the camera moves is served first.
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

    let target = expect gpu.createTarget({width: GiSize, height: GiSize})
    defer gpu.destroyTarget(target)

    // 576 probes give the scheduler a partial block. The budget traces 64 whole probes.
    const Counts = [9_u32, 8, 8]
    const Probes = Counts[0] * Counts[1] * Counts[2]
    const Slots  = 64_u32
    let scene    = redWallYard()
    var renderer = expect giRenderer(gpu, Counts, 1)
    renderer.settings.globalIllumination.rayBudget = Slots * 64
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    discard world.addLight(Light{kind: .Directional, intensity: 2}, Matrix4x4.createLookAt({}, {0.3, -1, 0.2}, {0, 0, 1}).inverted())
    var camera = giCamera({0.5, 0, 0}, 3)

    // The first round: every probe is fresh.
    var served: Array!{u32}
    served.resize(Probes)
    for _ in Probes / Slots
    {
        let schedule = scheduledFrame(gpu, ref renderer, ref world, camera, target)
        Swag.require(schedule.full.count == Slots and schedule.partial.isEmpty(), "fresh probes do not fill the budget")
        for probe in schedule.full
        {
            Swag.require(not schedule.status[probe].current)
            served[probe] += 1
        }
    }

    for count in served
    {
        Swag.require(count == 1, "a fresh probe is not served once in the first round")
    }

    // Known probes: most of the yard's are inactive. The probes the first round moved off a
    // surface are pending and take whole slots first; then every frame serves more probes than
    // slots.
    var inactive = 0_u64
    var wide     = 0
    for _ in 8
    {
        let schedule = scheduledFrame(gpu, ref renderer, ref world, camera, target)
        Swag.require(schedule.full.count * 64 + schedule.partial.count * ProbeVolume.FixedRays <= Slots * 64)
        if schedule.full.count + schedule.partial.count > Slots
        {
            wide += 1
        }

        for probe in schedule.partial
        {
            Swag.require(schedule.status[probe].state == Shading.ProbeInactive)
        }

        inactive += schedule.partial.count
    }

    Swag.require(inactive > 0)
    Swag.require(wide >= 6, "inactive probes take whole slots of the budget")

    // One probe along X: the plane entering the volume is fresh, and served before any other.
    camera.target.x += 1
    let moved  = scheduledFrame(gpu, ref renderer, ref world, camera, target)
    let volume = ref renderer.globalIllumination.volume
    let places = ref renderer.globalIllumination.constants
    var fresh  = 0
    for index in volume.probeCount()
    {
        if places.gridOf(index).x == volume.origins[0][0] + cast(s32, Counts[0] - 1)
        {
            fresh += 1
            Swag.require(not moved.status[index].current and moved.full.contains(index), "a probe entering the volume is not served first")
        }
    }

    Swag.require(fresh == 64)

    discard world.addLight(Light{kind: .Directional, intensity: 3}, Matrix4x4.createLookAt({}, {-0.3, -1, 0.2}, {0, 0, 1}).inverted())
    for _ in 8
    {
        discard scheduledFrame(gpu, ref renderer, ref world, camera, target)
    }

    // Current inactive probes leave the two priority sweeps empty.
    fillProbes(gpu, ref renderer, Shading.ProbeInactive, 0)
    let dormant = scheduledFrame(gpu, ref renderer, ref world, camera, target)
    Swag.require(dormant.full.isEmpty() and not dormant.partial.isEmpty())
    for status in dormant.status
    {
        Swag.require(status.sweep().sweep == 2)
    }

    // A single changed probe in the tail still takes precedence over the rest of the volume.
    fillProbes(gpu, ref renderer, Shading.ProbeActive)
    const LastProbe = Probes - 1
    var words = probeWords(gpu, ref renderer)
    words[LastProbe * 12 + 10] = cast #bit (u32, 3.0_f32)
    expect gpu.writeBuffer(renderer.globalIllumination.data, 0, Swag.makeSlice(cast([*] const u8, words.toSlice().buffer), words.count * 4))
    let changed = scheduledFrame(gpu, ref renderer, ref world, camera, target)
    Swag.require(changed.full.count and
                 changed.full[0] == LastProbe and
                 changed.status[LastProbe].sweep().sweep == 1)

    // Exercise the last packed priority and the first grid too large to
    // cache. The second frame must classify the entire grid again, including
    // the inactive probes that only need their fixed rays.
    for layers in [32_u32, 33]
    {
        var large = expect giRenderer(gpu, [16, 16, layers], 1)
        expect large.upload(scene)
        discard scheduledFrame(gpu, ref large, ref world, camera, target)
        let next = scheduledFrame(gpu, ref large, ref world, camera, target)
        Swag.require(next.full.count + next.partial.count == 16 * 16 * layers)
    }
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
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let scene  = cornellRoom(0.5)
    let camera = giCamera({0, 0, 0}, 1.5)

    let hardware              = gpu.features().rayQuery and RayTracingScene.isSupported(gpu)
    let names:   [5] string   = [hardware ? "probe trace (hardware)" : "probe trace", "probe relocation", "probe irradiance", "probe distances", "forward"]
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
            for _ in 16
            {
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            }

            let stats = renderer.frameStats()
            Swag.require(stats.gpuTimed and stats.passesMs <= stats.gpuMs)
            gpuMs[enabled] = stats.recentGpu.median
            if enabled
            {
                for name in names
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
