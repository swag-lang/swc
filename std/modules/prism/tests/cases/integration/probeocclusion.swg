#global private

using Core, Core.Math

// Side of the rendered images: odd, so that the center pixel looks along the camera axis.
const CorridorSize = 65_u32

// Half the width of the corridor, in meters: the walls stand at x = -0.45 and x = 0.45.
const CorridorHalfWidth = 0.45_f32

// Returns a rectangle of material `material` centered on `center`, spanning `u` and `v` from it
// both ways, facing along `v` cross `u`.
func corridorQuad(center, u, v: Vector3, material: u32)->Primitive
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

// A closed gray corridor 0.9 meters wide, 2 meters high and 6 meters long along Z, its floor at
// height zero, lit only by its ceiling, which glows white with 2 nits and reflects nothing.
// Every face looks inward.
func glowingCorridor()->Scene
{
    var result: #returntype
    var mesh:   Mesh
    let w = CorridorHalfWidth
    mesh.primitives.add(corridorQuad({0, 0, 0}, {w, 0, 0}, {0, 0, 3}, 0))
    mesh.primitives.add(corridorQuad({0, 2, 0}, {0, 0, 3}, {w, 0, 0}, 1))
    mesh.primitives.add(corridorQuad({-w, 1, 0}, {0, 0, 3}, {0, 1, 0}, 0))
    mesh.primitives.add(corridorQuad({w, 1, 0}, {0, 1, 0}, {0, 0, 3}, 0))
    mesh.primitives.add(corridorQuad({0, 1, -3}, {0, 1, 0}, {w, 0, 0}, 0))
    mesh.primitives.add(corridorQuad({0, 1, 3}, {w, 0, 0}, {0, 1, 0}, 0))
    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {0.3, 0.3, 0.3, 1}, metallic: 0, roughness: 1})
    result.materials.add(Material{baseColor: {0, 0, 0, 1}, metallic: 0, roughness: 1, emissive: {1, 1, 1}, emissiveStrength: 2})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Returns the pixel of a square image `size` texels across where `camera` sees `point`.
func corridorPixel(camera: OrbitCamera, point: Vector3, size: u32)->struct {x: s32, y: s32}
{
    let m = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let p = [point.x, point.y, point.z, 1_f32]
    var clip: [4] f32
    for j in 4
    {
        for i in 4
        {
            clip[j] += p[i] * m.m[i, j]
        }
    }

    return {cast(s32, (clip[0] / clip[3] * 0.5 + 0.5) * size), cast(s32, (0.5 - clip[1] / clip[3] * 0.5) * size)}
}

// Returns the mean linear red of the three by three pixels around `at`, decoded from sRGB.
func corridorLinear(image: Pixel.Image, at: struct {x: s32, y: s32})->f32
{
    var total = 0_f32
    for dy in 3
    {
        for dx in 3
        {
            let code = cast(f32, image.pixelColor(at.x + cast(s32, dx) - 1, at.y + cast(s32, dy) - 1).r) / 255
            total += code <= 0.04045 ? code / 12.92 : Math.pow((code + 0.055) / 1.055, 2.4)
        }
    }

    return total / 9
}

// Returns a stage that asks for the light through the blended surfaces, one question in each lane.
func occlusionStage()->string
{
    let visibility = swagFile("transparentvisibility.swg", #include("../../../src/renderer/transparency/shaders/transparentvisibility.swg"))
    let files      = [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, SwagTransparentEmission, visibility]
    return stageOver("askVisibility", files, """
        func flag(value: bool)->f32 => value ? 1.0_f32 : 0.0_f32
        func isFinite(value: f32)->bool => value == value and Swag.abs(value) < 1e30

        func askLane(push: *const TransparentVisibilityPush, lane: u32)->F32x4
        {
            const Down: F32x3 = [0, 0, -1]
            var tracer = Tracer!{TraceMode.TopOnly}{scene: push.scene}
            switch lane
            {
            case 7:
                let ray  = TraceRay.of([0.77, 0.19, 1], Down)
                let seen = tracer.receivers(ref ray, 1.18)
                return [seen.front.distance, seen.rear.distance, flag(seen.front.isFound() and seen.rear.isFound()), flag(seen.isOrdered and Swag.vecAll(seen.opacity == 0.5))]

            case 8:
                let ray     = TraceRay.of([0.27, 0.19, 1], Down)
                let seen    = tracer.receivers(ref ray, 1.18)
                let sampled = tracer.closest(ray.origin, Down, 1.18)
                return [flag(seen.front.instance == sampled.instance), flag(Swag.abs(seen.front.distance - sampled.distance) < 1e-5), flag(not seen.rear.isFound()), flag(not seen.isOrdered)]

            case 9:  return [cast(f32, frontRays([0.04, 0.5], 0.1)), cast(f32, frontRays([0.04, 0.5], 0.9)), cast(f32, frontRays([0.5, 0.5], 0.1)), cast(f32, frontRays([0.5, 0.5], 0.9))]
            case 10: return unpackTransparentEmission(packTransparentEmission([8, 2, 0.5, 0.6]))
            case 11: return [emitterReach(0.5_f32, 0), emitterReach(0.5_f32, 0.5), emitterReach(0.5_f32, 0.70710678), emitterReach(0.5_f32, 1)]
            case 12:
                const Up: F32x3 = [0, 0, 1]
                let below    = triangleIrradiance(Up, [0, 0, -1], [1, 0, -1], [0, 1, -1], 0.5)
                let coplanar = triangleIrradiance(Up, [0, 0, 0], [1, 0, 0], [0, 1, 0], 0.5)
                let clipped  = triangleIrradiance(Up, [0, 0, 1], [0, 0, -1], [0, 1, 0], 1)
                let above    = triangleIrradiance(Up, [0, 0, 1], [1, 0, 1], [0, 1, 1], 0.5)
                return [flag(below == 0), flag(coplanar == 0), flag(isFinite(clipped)), flag(above > 0 and isFinite(above))]
            }

            const Reach: [7] f32 = [0.85, 0.95, 1.02, 1.1, 1.15, 1.15, 2]
            return [tracer.visibility([0.27, 0.19, 1], Down, Reach[lane], lane == 5 ? 0.0625_f32 : 0.015625), 0, 0, 1]
        }

        #[Swag.Shader.Compute(13)]
        func askVisibility(push: TransparentVisibilityPush)
        {
            let lane = Swag.Shader.localInvocationId().x
            Swag.Shader.store(imageAt!{.Rgba32F}(push.destination.descriptor), [cast(s32, lane), 0], askLane(ref push, lane))
        }

        """)
}

// A near-field ray passes the product of up to four films' uncovered fractions. The fifth
// uses the ray threshold. A clear mask lets the ray pass, and opaque geometry stops it.
// The primary query keeps two receivers before a solid blocker and samples a deeper stack.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not gpu.features().storageTextures
    {
        return
    }

    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 1, 1, 0.5}, alphaMode: .Blend, doubleSided: true})
    scene.materials.add(Material{baseColor: {1, 1, 1, 0.25}, alphaMode: .Mask, alphaCutoff: 0.5,
                                 doubleSided: true})
    scene.materials.add(Material{doubleSided: true})
    var mesh: Mesh
    mesh.primitives.add(corridorQuad({0, 0, 0.2}, {1, 0, 0}, {0, 1, 0}, 1))
    mesh.primitives.add(corridorQuad({0, 0, 0.1}, {1, 0, 0}, {0, 1, 0}, 0))
    mesh.primitives.add(corridorQuad({0, 0, 0}, {1, 0, 0}, {0, 1, 0}, 0))
    mesh.primitives.add(corridorQuad({0, 0, -0.04}, {1, 0, 0}, {0, 1, 0}, 0))
    mesh.primitives.add(corridorQuad({0, 0, -0.08}, {1, 0, 0}, {0, 1, 0}, 0))
    mesh.primitives.add(corridorQuad({0, 0, -0.12}, {1, 0, 0}, {0, 1, 0}, 0))
    mesh.primitives.add(corridorQuad({0, 0, -0.3}, {1, 0, 0}, {0, 1, 0}, 2))
    mesh.primitives.add(corridorQuad({0.75, 0, -0.02}, {0.25, 0, 0}, {0, 1, 0}, 2))

    // This single-sided card faces away from the camera ray of item 7. Both
    // double-sided receivers must remain in their original slots behind it.
    scene.materials.add(Material{baseColor: {1, 1, 1, 0.75}, alphaMode: .Blend, doubleSided: false})
    mesh.primitives.add(corridorQuad({0.75, 0, 0.25}, {0.25, 0, 0}, {0, 1, 0}, 3))
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.globalIllumination.enabled   = true
    renderer.settings.globalIllumination.cascades  = 1
    renderer.settings.globalIllumination.rayBudget = 128
    renderer.settings.tracedReflections.enabled    = true
    expect renderer.upload(ref scene)
    renderer.settings.tracedReflections.enabled = false
    var world: RenderWorld
    world.extract(ref scene)

    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(renderer.rayScene.frame.hasTop())

    const Stage = #run occlusionStage()
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: Stage, name: "test.probeocclusion"},
                                                     pushConstantBytes: cast(u32, #sizeof(Shading.TransparentVisibilityPush))})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 13, height: 1, format: .Rgba32Float, storage: true}, [])
    defer gpu.destroyTexture(output)
    let destination = expect gpu.createStorageTextureDescriptor(output, 0)
    defer gpu.destroyDescriptor(destination)

    let constants = Shading.TransparentVisibilityPush{scene: renderer.rayScene.tables(), destination: destination.index}
    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(constants)
    commands.dispatch(1)
    commands.barrier(Barrier.ofTexture(output, .ShaderWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    let result = expect Prism.readTexture(gpu, {output})
    requireTexel(result, 0, 0, {1, 0, 0, 1})
    requireTexel(result, 1, 0, {0.5, 0, 0, 1})
    requireTexel(result, 2, 0, {0.25, 0, 0, 1})
    requireTexel(result, 3, 0, {0.0625, 0, 0, 1})
    requireTexel(result, 4, 0, {1, 0, 0, 1})
    requireTexel(result, 5, 0, {0, 0, 0, 1})
    requireTexel(result, 6, 0, {0, 0, 0, 1})
    requireTexel(result, 7, 0, {0.9, 1, 1, 1})
    requireTexel(result, 8, 0, {1, 1, 1, 1})
    requireTexel(result, 9, 0, {1, 0, 1, 1})
    requireTexel(result, 10, 0, {8, 2, 0.5, 0.6}, 0.04)
    requireTexel(result, 11, 0, {2, 1, 0.5, 0.5})
    requireTexel(result, 12, 0, {1, 1, 1, 1})
    Swag.require(device.stats().stateMismatches == 0)
}

func unpackFilteredAmbient(packed: f32)->Vector4
{
    let bits = cast #bit (u32, Math.abs(packed))
    let x    = cast #bit (s8, cast(u8, bits & 255))
    let y    = cast #bit (s8, cast(u8, (bits >> 8) & 255))
    let z    = cast #bit (s8, cast(u8, (bits >> 16) & 255))
    return {cast(f32, x) / 127, cast(f32, y) / 127, cast(f32, z) / 127, (cast(f32, bits >> 24) - 1) / 125}
}

// The filter combines samples and history across both slots of a placement. It keeps
// reflected and diffuse visibility separate and clamps old shadows to the current footprint.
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

    let twoRays           = cast #bit (f32, 0x0200_0000_u32)
    let emittingRays      = cast #bit (f32, 0x0299_091F_u32)
    let blockedX          = cast #bit (f32, 0x0100_007F_u32)
    let blockedY          = cast #bit (f32, 0x0100_A100_u32)
    let samples: [48] f32 = [0, 1, 11, blockedX,
                             1, 0.5, 21, 0,
                             1, 1, 12, 0,
                             0.25, 1, 12, blockedY,
                             1, 2, 12, twoRays,
                             -1.5, 2, 12, emittingRays,
                             1, 0, 0, 0,
                             1, 1, 11, twoRays,
                             1, 0, 0, 0,
                             1, 0, 0, 0,
                             1, 0, 0, 0,
                             -2, 3, 13, twoRays]
    let source = expect gpu.createTexture({width: 12, height: 1, format: .Rgba32Float, mipmaps: false},
                                          bytesOf(samples))
    defer gpu.destroyTexture(source)
    let filtered = expect gpu.createTexture({width: 6, height: 1, format: .Rgba32Float, mipmaps: false,
                                             storage: true},
                                            [])
    defer gpu.destroyTexture(filtered)
    let placements = expect gpu.createTexture({width: 6, height: 1, format: .Rg32Float, mipmaps: false,
                                               storage: true},
                                              [])
    defer gpu.destroyTexture(placements)
    let priorSample            = cast #bit (f32, 0x6500_0020_u32)
    let openReflection         = -cast #bit (f32, 0x7E00_0000_u32)
    let emissiveReflection     = -cast #bit (f32, 0x6699_091F_u32)
    let priorSamples: [24] f32 = [0, 0, priorSample, 1,
                                  0, 0, priorSample, 1,
                                  priorSample, 2, 0, 0,
                                  0, 0, 0, 0,
                                  priorSample, 2, 0, 0,
                                  openReflection, 2, emissiveReflection, 3]
    let priorKeys: [12] f32 = [0, 11, 0, 12, 12, 0, 0, 0, 12, 0, 12, 13]
    let prior = expect gpu.createTexture({width: 6, height: 1, format: .Rgba32Float, mipmaps: false}, bytesOf(priorSamples))
    defer gpu.destroyTexture(prior)
    let priorPlacements = expect gpu.createTexture({width: 6, height: 1, format: .Rg32Float, mipmaps: false}, bytesOf(priorKeys))
    defer gpu.destroyTexture(priorPlacements)
    let sourceEntry = expect gpu.createTextureDescriptor(source)
    defer gpu.destroyDescriptor(sourceEntry)
    let filteredEntry = expect gpu.createStorageTextureDescriptor(filtered, 0)
    defer gpu.destroyDescriptor(filteredEntry)
    let placementsEntry = expect gpu.createStorageTextureDescriptor(placements, 0)
    defer gpu.destroyDescriptor(placementsEntry)
    let priorEntry = expect gpu.createTextureDescriptor(prior)
    defer gpu.destroyDescriptor(priorEntry)
    let priorPlacementsEntry = expect gpu.createTextureDescriptor(priorPlacements)
    defer gpu.destroyDescriptor(priorPlacementsEntry)
    let pipeline = expect gpu.createComputePipeline(TransparentVisibilityPass.filterDesc())
    defer gpu.destroyPipeline(pipeline)

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(filtered, .ShaderRead, .ShaderWrite))
    commands.barrier(Barrier.ofTexture(placements, .ShaderRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(Shading.TransparentFilterPush{clipToPrevious: columnsOf(Matrix4x4.createIdentity()),
                                                                   source: sourceEntry.index, destination: filteredEntry.index,
                                                                   previous: priorEntry.index, previousPlacements: priorPlacementsEntry.index,
                                                                   placements: placementsEntry.index, reach: 0.3})
    commands.dispatch(1)
    commands.barrier(Barrier.ofTexture(filtered, .ShaderWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    let result        = expect Prism.readTexture(gpu, {filtered})
    let contact       = texelAt(result, 0, 0)
    let swapped       = texelAt(result, 1, 0)
    let reconstructed = texelAt(result, 2, 0)
    let blocked       = unpackFilteredAmbient(contact.x)
    let rear          = unpackFilteredAmbient(swapped.z)
    let neighbor      = unpackFilteredAmbient(reconstructed.x)
    Swag.require(contact.y == 1 and swapped.y == 0.5 and swapped.w == 1 and reconstructed.y == 1)
    Swag.require(Math.abs(blocked.x - 0.28125) < 0.008 and Math.abs(blocked.w - 0.7625) < 0.008)
    Swag.require(Math.abs(rear.x - 0.025) < 0.008 and Math.abs(rear.w - 0.8) < 0.008)
    Swag.require(Math.abs(neighbor.y + 0.09375) < 0.008 and Math.abs(neighbor.w - 0.25) < 0.008)
    Swag.require(unpackFilteredAmbient(swapped.x).w == 1)
    Swag.require(unpackFilteredAmbient(texelAt(result, 4, 0).x).w == 1)
    let reflected = texelAt(result, 5, 0)
    Swag.require(reflected.x < 0 and reflected.z < 0 and reflected.y == 2 and reflected.w == 3)
    Swag.require(Math.abs(unpackFilteredAmbient(reflected.x).w - 0.5) < 0.008)

    // The front emission enters with its measured coverage. The rear emission has left.
    let packed  = cast #bit (u32, Math.abs(reflected.x))
    let cleared = cast #bit (u32, Math.abs(reflected.z))
    Swag.require((packed & 0x00FF_FFFF) == 0x0059_04B3)
    Swag.require((cleared & 0x00FF_FFFF) == 0 and unpackFilteredAmbient(reflected.z).w == 1)
    Swag.require(device.stats().stateMismatches == 0)
}

// A round prop under a uniform sky has a soft contact shadow. Mixing the square roots of
// the probe light can draw a much darker corner where bright floor probes meet a dark probe.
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

    const Sides = 64_u32
    const Size  = 192_u32
    let center  = Vector3{0.13, 0, -0.13}
    let rise    = Vector3{0, 0.57, 0}
    var wall    = Primitive{material: 1}
    var cap     = Primitive{material: 1}
    cap.positions.add(center + rise)
    cap.normals.add({0, 1, 0})
    for i in Sides
    {
        let angle  = Angle.fromDegrees(360 * cast(f32, i) / cast(f32, Sides))
        let normal = Vector3{angle.cos(), 0, angle.sin()}
        let foot   = center + normal * 0.32
        let next   = (i + 1) % Sides
        wall.positions.add([foot, foot + rise])
        wall.normals.add([normal, normal])
        wall.indices.add([2 * i, 2 * i + 1, 2 * next + 1, 2 * i, 2 * next + 1, 2 * next])
        cap.positions.add(foot + rise)
        cap.normals.add({0, 1, 0})
        cap.indices.add([0, next + 1, i + 1])
    }

    var scene: Scene
    scene.materials.add(Material{baseColor: {0.64, 0.62, 0.59, 1}, metallic: 0, specular: {factor: 0}})
    scene.materials.add(Material{baseColor: {0.30, 0.105, 0.065, 1}, metallic: 0, specular: {factor: 0}})
    scene.meshes.resize(2)
    scene.meshes[0].primitives.add(corridorQuad({}, {4, 0, 0}, {0, 0, 4}, 0))
    scene.meshes[1].primitives.add(#move wall)
    scene.meshes[1].primitives.add(#move cap)
    scene.nodes.add([Node{mesh: 0}, Node{mesh: 1}])
    scene.roots.add([0_u32, 1_u32])
    var world: RenderWorld
    world.extract(ref scene)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings = {toneMapper: .Clamp, samples: 1, exposure: {1.45}, solarSky: {enabled: false},
                         environmentIntensity: 1, shadows: {enabled: false}, resolution: {maxPixels: 0, maxScale: 1}}
    renderer.settings.globalIllumination = {enabled: true, probeCounts: [12, 8, 12], cascades: 1,
                                            probeSpacing: 0.25, raysPerProbe: 64, rayBudget: 73728, hysteresis: 0.965}
    let sky = uniformEnvironment(0.5)
    expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4,
                                         specularSamples: 16, irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
    expect renderer.upload(ref scene)
    let camera = OrbitCamera{target: {0.25, 0.10, -0.13}, distance: 2.45, yaw: Angle.fromDegrees(15),
                             pitch: Angle.fromDegrees(56), sceneRadius: 6, verticalFov: Angle.fromDegrees(49)}
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    for _ in 64
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let image  = expect Prism.readTarget(gpu, target)
    let corner = corridorLinear(image, corridorPixel(camera, {-0.33, 0, -0.18}, Size))
    let rim    = corridorLinear(image, corridorPixel(camera, {0.59, 0, -0.085}, Size))
    let open   = corridorLinear(image, corridorPixel(camera, {0.5, 0, 0.8}, Size))
    Console.printf("pot probe shadow relative to open floor: corner %, rim %\n", corner / open, rim / open)
    Swag.require(open > 0.25, "the sky lights the exposed floor")
    Swag.check(corner > 0.34 * open, "the round prop must not cast a dark rectangular corner")
    Swag.check(rim < 0.9 * open, "the contact shadow around the prop stays visible")
}

// A raised tabletop blocks most of the sky seen by the floor underneath it. Preserve that
// world-space shadow through a pane as well as in the direct view of the floor.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    const Size = 97_u32
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)

    var scene: Scene
    scene.materials.add(Material{baseColor: {0.5, 0.5, 0.5, 1}, metallic: 0, roughness: 1})
    scene.materials.add(Material{baseColor: {0.05, 0.05, 0.05, 1}, metallic: 0, roughness: 1,
                                 doubleSided: true})
    scene.materials.add(Material{baseColor: {0.8, 0.9, 1, 1}, metallic: 0, roughness: 0,
                                 transmission: 1, ior: 1})

    var room: Mesh
    room.primitives.add(corridorQuad({0, 0, 0}, {2.1, 0, 0}, {0, 0, 2.2}, 0))
    room.primitives.add(corridorQuad({-0.65, 0.58, -0.15}, {0.95, 0, 0}, {0, 0, 1.0}, 1))
    scene.meshes.add(#move room)

    var pane: Mesh
    pane.primitives.add(corridorQuad({0, 0.75, 1.6}, {0, 0.75, 0}, {1.5, 0, 0}, 2))
    scene.meshes.add(#move pane)
    scene.nodes.add(Node{mesh: 0})
    scene.nodes.add(Node{mesh: 1})
    scene.roots.add(0)

    var camera: OrbitCamera
    camera.target      = {0, 0.42, 0}
    camera.distance    = 3.8
    camera.pitch       = Angle.fromDegrees(4)
    camera.sceneRadius = 3
    let covered = corridorPixel(camera, {-0.65, 0, -0.15}, Size)
    let open    = corridorPixel(camera, {1.05, 0, -0.15}, Size)

    var sky       = Pixel.Image.create(16, 8, .RGBF32)
    let skyTexels = cast([*] f32, sky.pixels.storage())
    for channel in 16 * 8 * 3
    {
        skyTexels[channel] = 0.5
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.samples          = 1
    renderer.settings.toneMapper       = .Clamp
    renderer.settings.solarSky.enabled = false
    renderer.settings.headlight        = 0
    expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4,
                                         specularSamples: 16, irradianceSize: 8,
                                         sheenSize: 8, sheenSamples: 8})
    with ref renderer.settings.globalIllumination
    {
        .probeCounts  = [12, 6, 12]
        .probeSpacing = 0.35
        .cascades     = 1
        .raysPerProbe = 64
        .rayBudget    = 12 * 6 * 12 * 64
    }

    with ref renderer.settings.screenSpace
    {
        .enabled             = true
        .reflections.enabled = false
        .diffuse.enabled     = false
    }

    var world: RenderWorld
    var contrast, openLight: [2, 2] f32
    for glazing in 2
    {
        if glazing == 1
        {
            scene.roots.add(1)
        }

        world.extract(ref scene)
        for probes in 2
        {
            renderer.settings.globalIllumination.enabled = probes == 1
            expect renderer.upload(ref scene)
            for _ in probes == 1 ? 20 : 6
            {
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            }

            let image = expect Prism.readTarget(gpu, target)
            openLight[glazing, probes] = corridorLinear(image, open)
            contrast[glazing, probes]  =
                corridorLinear(image, covered) / Math.max(openLight[glazing, probes], 1e-4)
        }
    }

    Console.printf("tabletop shadow, open room % to %, through glass % to %\n",
                   contrast[0, 0],
                   contrast[0, 1],
                   contrast[1, 0],
                   contrast[1, 1])
    Swag.require(openLight[0, 1] > 0.06, "the sky lights the exposed floor")
    Swag.require(openLight[1, 1] < openLight[0, 1] * 0.94, "the forward pass tints the floor")
    for glazing in 2
    {
        Swag.require(contrast[glazing, 1] < contrast[glazing, 0] * 0.75,
                     "probe visibility darkens the floor under an occluder beyond screen-space reach")
    }

    Swag.require(Math.abs(contrast[0, 1] - contrast[1, 1]) < 0.08,
                 "the glass preserves the shadow relative to the open floor")
    Swag.require(device.stats().stateMismatches == 0)
}

// Reversing two lit films must preserve their indirect light, including the near-field shadows
// beside the walls. The films intersect away from the center of the image.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not ScreenSpaceLighting.supports(gpu.features())
    {
        return
    }

    let target = expect gpu.createTarget({width: CorridorSize, height: CorridorSize})
    defer gpu.destroyTarget(target)

    var scene = glowingCorridor()
    scene.materials.add(Material{baseColor: {0.72, 0.45, 0.22, 0.55}, metallic: 0, roughness: 1,
                                 alphaMode: .Blend})
    scene.materials.add(Material{baseColor: {0.22, 0.46, 0.72, 0.45}, metallic: 0, roughness: 1,
                                 alphaMode: .Blend})
    var amber, blue: Mesh
    amber.primitives.add(corridorQuad({0, 0.86, 0.12}, {0, 0.42, 0}, {0.42, 0, 0.14}, 2))
    blue.primitives.add(corridorQuad({0.025, 0.91, 0.081}, {0, 0.39, 0}, {0.4, 0, -0.19}, 3))
    scene.meshes.add(#move amber)
    scene.meshes.add(#move blue)
    scene.nodes.add(Node{mesh: 1, sourceIndex: 9})
    scene.nodes.add(Node{mesh: 2, sourceIndex: 4})
    scene.roots.add([1_u32, 2])

    var camera: OrbitCamera
    camera.target      = {0, 0.89, 0}
    camera.distance    = 1.24
    camera.sceneRadius = 4
    var world:  RenderWorld
    var frames: [2] Pixel.Image
    for order in 2
    {
        if order == 1
        {
            // The importer can also renumber the nodes while preserving their source identity.
            scene.nodes.swap(1, 2)
        }

        world.extract(ref scene)
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.samples    = 1
        renderer.settings.toneMapper = .Clamp
        renderer.settings.environmentIntensity = 0
        renderer.settings.headlight  = 0
        with ref renderer.settings.globalIllumination
        {
            .enabled      = true
            .probeCounts  = [4, 6, 14]
            .probeSpacing = 0.5
            .cascades     = 1
            .raysPerProbe = 64
            .rayBudget    = 4 * 6 * 14 * 64
        }

        with ref renderer.settings.screenSpace
        {
            .enabled             = true
            .reflections.enabled = false
            .diffuse.enabled     = false
        }

        renderer.settings.tracedReflections.enabled = true
        expect renderer.upload(ref scene)
        renderer.settings.tracedReflections.enabled = false
        for _ in 20
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        frames[order] = expect Prism.readTarget(gpu, target)
    }

    var changed = 0_u32
    for y in CorridorSize
    {
        for x in CorridorSize where frames[0].pixelColor(x, y) != frames[1].pixelColor(x, y)
        {
            changed += 1
        }
    }

    Console.printf("lit film pixels changed after reversing submission %\n", changed)
    Swag.require(changed == 0, "the lighting of the alpha films depends on submission order")
    Swag.require(device.stats().stateMismatches == 0)
}

// The screen-space occlusion of probe light (std.prism.023). Probes half a meter apart light a
// closed corridor narrower than the default occlusion radius; they already hold how its walls and
// ceiling hide one another beyond their spacing. With the screen-space occlusion, alone or with
// the screen-space diffuse light, the middle of the floor keeps the light the probes give it alone,
// within a twentieth, while the inner corner of the floor and a wall, closer than the spacing,
// still darkens against the middle.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not GlobalIllumination.isSupported(gpu) or not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let target = expect gpu.createTarget({width: CorridorSize, height: CorridorSize})
    defer gpu.destroyTarget(target)

    // From 1.7 meters above the middle of the floor, looking down: the walls run along the left
    // and right edges of the image.
    var camera: OrbitCamera
    camera.target      = {0, 0, 0}
    camera.distance    = 1.7
    camera.pitch       = Angle.fromDegrees(89)
    camera.sceneRadius = 4
    let middle = corridorPixel(camera, {0, 0, 0}, CorridorSize)
    let corner = corridorPixel(camera, {CorridorHalfWidth - 0.04, 0, 0}, CorridorSize)

    // Renders twelve frames of the corridor, with the screen-space occlusion when `occlusion` and
    // the screen-space diffuse light when `diffuse`. A black material occlusion map simulates
    // a glTF surface whose baked visibility says it receives no ambient light. A negative
    // `materialOcclusion` omits the map, otherwise it sets the map's strength.
    func renderCorridor(gpu: IDevice, target: TargetHandle, camera: OrbitCamera, middle, corner: struct {x: s32, y: s32}, occlusion, diffuse: bool, materialOcclusion = -1_f32, blendFloor = false)->struct {middle: f32, corner: f32} fail
    {
        var scene = glowingCorridor()
        if materialOcclusion >= 0
        {
            let texel: [4] u8 = [0, 255, 0, 255]
            scene.images.add(Pixel.Image.create(1, 1, .RGBA8, texel))
            scene.textures.add(Texture{image: 0})
            scene.materials[0].setTexture(.MetallicRoughness, {texture: 0})
            scene.materials[0].setTexture(.Occlusion, {texture: 0})
            scene.materials[0].occlusionStrength = materialOcclusion
            for ref primitive in scene.meshes[0].primitives
            {
                var uv: Array!{Vector2}
                uv.resize(primitive.positions.count)
                primitive.texCoordSets.add(#move uv)
            }
        }

        if blendFloor
        {
            var floor = scene.materials[0]
            floor.alphaMode = .Blend
            scene.meshes[0].primitives[0].material = cast(u32, scene.materials.count)
            scene.materials.add(floor)
        }

        var renderer = try Renderer.create(gpu, {quality: .Reference})
        renderer.settings.toneMapper = .Clamp
        renderer.settings.environmentIntensity = 0
        with ref renderer.settings.globalIllumination
        {
            .enabled      = true
            .probeCounts  = [4, 6, 14]
            .probeSpacing = 0.5
            .cascades     = 1
            .raysPerProbe = 64
            .rayBudget    = 4 * 6 * 14 * 64
        }

        with ref renderer.settings.screenSpace
        {
            .enabled              = occlusion or diffuse
            .occlusion.enabled    = occlusion
            .occlusion.resolution = .Full
            .reflections.enabled  = false
            .diffuse.enabled      = diffuse
        }

        try renderer.upload(scene)
        var world: RenderWorld
        world.extract(scene)
        for _ in 12
        {
            try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let image = try Prism.readTarget(gpu, target)
        return {corridorLinear(image, middle), corridorLinear(image, corner)}
    }

    let probes   = expect renderCorridor(gpu, target, camera, middle, corner, false, false)
    let occluded = expect renderCorridor(gpu, target, camera, middle, corner, true, false)
    let screen   = expect renderCorridor(gpu, target, camera, middle, corner, true, true)
    let unbaked  = expect renderCorridor(gpu, target, camera, middle, corner, false, false, 0)
    let baked    = expect renderCorridor(gpu, target, camera, middle, corner, false, false, 1)
    Console.printf("probe occlusion: middle %, % with occlusion, % with diffuse light; corner %, %, %\n", probes.middle, occluded.middle, screen.middle, probes.corner, occluded.corner, screen.corner)
    Swag.require(probes.middle > 0.05, "the probes do not light the corridor")
    Swag.require(Math.abs(occluded.middle - probes.middle) <= probes.middle * 0.05, "the screen-space occlusion darkens light the probes already occlude")
    Swag.require(Math.abs(screen.middle - probes.middle) <= probes.middle * 0.05, "the screen-space diffuse light darkens light the probes already occlude")
    Swag.require(occluded.corner / occluded.middle < probes.corner / probes.middle * 0.9, "the screen-space occlusion leaves the inner corner unoccluded")
    Console.printf("probe light with material occlusion disabled % and enabled %\n", unbaked.middle, baked.middle)
    Swag.require(Math.abs(unbaked.middle - probes.middle) <= probes.middle * 0.2,
                 "the packed map changes probe lighting with material occlusion disabled")
    Swag.require(Math.abs(baked.middle - unbaked.middle) <= unbaked.middle * 0.05,
                 "material occlusion darkens traced light")
    if gpu.features().rayQuery
    {
        let blended  = expect renderCorridor(gpu, target, camera, middle, corner, false, false, blendFloor: true)
        let shadowed = expect renderCorridor(gpu, target, camera, middle, corner, true, false, blendFloor: true)
        Console.printf("transparent probe occlusion: middle % to %, corner % to %\n",
                       blended.middle,
                       shadowed.middle,
                       blended.corner,
                       shadowed.corner)
        Swag.require(Math.abs(shadowed.middle - blended.middle) <= blended.middle * 0.05,
                     "transparent occlusion darkens a point beyond the near field of the wall")
        Swag.require(shadowed.corner / shadowed.middle < blended.corner / blended.middle * 0.9,
                     "the alpha-blended floor loses the indirect shadow of the wall")
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// The sun hits the roof of a closed corridor from above. Its vertical end wall has
// zero direct irradiance and can only acquire the color of the roof through the probes.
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

    let target = expect gpu.createTarget({width: CorridorSize, height: CorridorSize})
    defer gpu.destroyTarget(target)

    func wall(gpu: IDevice, target: TargetHandle, tint: Vector3, blocked: bool, blendOpacity = -1_f32, rayQueries = false, glass = false, thickness = 0_f32, absorbing = false)->Pixel.Color fail
    {
        var scene = glowingCorridor()
        scene.materials[1] = Material{metallic: 0, roughness: 1, baseColor: {0, 0, 0, 1},
                                      diffuseTransmission: {factor: 0.5, color: tint}}
        scene.lights.add(Light{kind: .Directional, intensity: 4})
        scene.nodes.add(Node{light: 0, hasMatrix: true, matrix: Matrix4x4.createLookAt({}, {0, -1, 0}, {0, 0, 1}).inverted()})
        scene.roots.add(1)
        if blocked
        {
            var material = 0_u32
            if glass
            {
                material = cast(u32, scene.materials.count)
                var pane = Material{baseColor: {0.1, 0.9, 0.1, 1}, metallic: 0, roughness: 0, transmission: 1}
                pane.volume.thickness = thickness
                if absorbing
                {
                    pane.volume.attenuationColor    = {0, 0, 0}
                    pane.volume.attenuationDistance = 0.001
                }

                scene.materials.add(pane)
            }
            else if blendOpacity >= 0
            {
                material = cast(u32, scene.materials.count)
                scene.materials.add(Material{baseColor: {0, 0, 0, blendOpacity}, alphaMode: .Blend, doubleSided: true})
            }

            scene.meshes[0].primitives.add(corridorQuad({0, 2.1, 0}, {0, 0, 3.2}, {0.6, 0, 0}, material))
        }

        var renderer = try Renderer.create(gpu, {quality: .Reference})
        renderer.settings.toneMapper = .Clamp
        renderer.settings.environmentIntensity = 0

        // Isolate probe transmission for the shell pair. The raster filter
        // would otherwise tint the direct light in the clear case alone.
        if thickness > 0
        {
            renderer.settings.shadows.enabled = false
        }

        with ref renderer.settings.globalIllumination
        {
            .enabled      = true
            .probeCounts  = [4, 6, 14]
            .probeSpacing = 0.5
            .cascades     = 1
            .raysPerProbe = 64
            .rayBudget    = 4 * 6 * 14 * 64
        }

        var camera: OrbitCamera
        camera.target      = {0, 1, -3}
        camera.distance    = 1.5
        camera.sceneRadius = 4
        renderer.settings.tracedReflections.enabled = rayQueries
        var world: RenderWorld
        world.extract(ref scene)
        try renderer.upload(ref scene)
        renderer.settings.tracedReflections.enabled = false
        for _ in 20
        {
            try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let image = try Prism.readTarget(gpu, target)
        return image.pixelColor(CorridorSize / 2, CorridorSize / 2)
    }

    let red  = expect wall(gpu, target, {1, 0, 0}, false)
    let blue = expect wall(gpu, target, {0, 0, 1}, false)
    let dark = expect wall(gpu, target, {1, 0, 0}, true)
    Console.printf("corridor wall RGB, red sheet % % %, blue sheet % % %, covered % % %\n",
                   red.r,
                   red.g,
                   red.b,
                   blue.r,
                   blue.g,
                   blue.b,
                   dark.r,
                   dark.g,
                   dark.b)
    Swag.require(red.r > red.b + 15 and blue.b > blue.r + 15)
    Swag.require(dark.r + 15 < red.r)

    let clear = expect wall(gpu, target, {1, 0, 0}, true, 0)
    let half  = expect wall(gpu, target, {1, 0, 0}, true, 0.5)
    let solid = expect wall(gpu, target, {1, 0, 0}, true, 1)
    Console.printf("corridor wall red, clear % half % solid %\n", clear.r, half.r, solid.r)
    Swag.require(Math.abs(cast(s32, clear.r) - red.r) <= 2, "zero blend opacity passes sunlight to the probes")
    Swag.require(half.r > solid.r + 5 and half.r + 5 < clear.r, "partial coverage passes some sunlight")
    Swag.require(solid.r <= dark.r + 2, "full blend opacity occludes sunlight from the probes")

    let white        = Vector3{1, 1, 1}
    let throughGlass = expect wall(gpu, target, white, true, glass: true)
    Console.printf("corridor wall RGB through thin glass: % % %\n", throughGlass.r, throughGlass.g, throughGlass.b)
    Swag.require(throughGlass.g > throughGlass.r + 10 and throughGlass.g > dark.g + 20,
                 "a thin glass pane should tint the sunlight that reaches the probes")
    let shell = expect wall(gpu, target, white, true, glass: true, thickness: 0.01)
    let dense = expect wall(gpu, target, white, true, glass: true, thickness: 0.01, absorbing: true)
    Console.printf("corridor shell RGB % % %, absorbing % % %\n", shell.r, shell.g, shell.b, dense.r, dense.g, dense.b)

    // Both volumes receive the same direct light. Isolate the green bounce from the probes.
    let greenGain = cast(s32, shell.g) - dense.g
    let redGain   = cast(s32, shell.r) - dense.r
    Swag.require(greenGain > 10 and greenGain > redGain + 10,
                 "the probes transmit the green tint through clear glass")
    if gpu.features().rayQuery
    {
        let rayRed  = expect wall(gpu, target, {1, 0, 0}, false, rayQueries: true)
        let rayHalf = expect wall(gpu, target, {1, 0, 0}, true, 0.5, true)
        Console.printf("corridor wall red with ray queries, clear % half %\n", rayRed.r, rayHalf.r)
        Swag.require(Math.abs(cast(s32, rayRed.r) - red.r) <= 2, "ray queries preserve the thin sheet's sun visibility")
        Swag.require(Math.abs(cast(s32, rayHalf.r) - half.r) <= 4, "ray queries preserve blend coverage for probe lighting")
        let rayGlass = expect wall(gpu, target, white, true, rayQueries: true, glass: true)
        Swag.require(Math.abs(cast(s32, rayGlass.g) - throughGlass.g) <= 4,
                     "ray queries preserve thin glass transmission for probe lighting")
    }
}
