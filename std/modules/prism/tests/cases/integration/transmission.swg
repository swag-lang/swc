#global private

using Core, Core.Math

// Adds to `scene` a square of `halfSize` facing +Z, at depth `z`, drawn with material
// `material`, under a node moved by `translation`, turned by `angle` radians around Y and scaled
// by `scale`. Its texture coordinates run from 0 on the left to 1 on the right.
internal func addSquare(scene: *Prism.Scene, halfSize, z: f32, material: u32, angle: f32 = 0, scale: f32 = 1, translation: Vector3 = {})
{
    var primitive: Prism.Primitive
    let corners:   [4] Vector3 = [{-halfSize, -halfSize, z}, {halfSize, -halfSize, z}, {halfSize, halfSize, z}, {-halfSize, halfSize, z}]
    primitive.positions.add(corners)
    for _ in 4
    {
        primitive.normals.add({0, 0, 1})
    }

    let texCoords: [4] Vector2 = [{0, 1}, {1, 1}, {1, 0}, {0, 0}]
    var set:       Array!{Vector2}
    set.add(texCoords)
    primitive.texCoordSets.add(#move set)

    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    primitive.indices.add(indices)
    primitive.material = material

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: cast(s32, scene.meshes.count - 1),
                               translation: translation,
                               rotation: Quaternion.fromAxisAngle({0, 1, 0}, angle),
                               scale: {scale, scale, scale}})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Builds a wall one unit behind the origin, unlit, black left of X = 0 and white right of it,
// and in front of it, through the origin, the square `slab` refracts with, turned by `angle`
// radians around Y and scaled by `scale`.
func refractingScene(slab: Prism.Material, angle: f32 = 0, scale: f32 = 1)->Prism.Scene
{
    var result: #returntype
    let texels: [8] u8 = [0, 0, 0, 255, 255, 255, 255, 255]
    result.images.add(Pixel.Image.create(2, 1, .RGBA8, texels))
    result.samplers.add(Prism.Sampler{magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    result.textures.add(Prism.Texture{image: 0, sampler: 0})

    var wall = Prism.Material{unlit: true}
    wall.setTexture(.BaseColor, {texture: 0})
    result.materials.add(wall)
    result.materials.add(slab)

    addSquare(ref result, 4, -1, 0)
    addSquare(ref result, 1 / scale, 0, 1, angle, scale)
    return result
}

// Returns a camera three units in front of the origin, looking at it along -Z.
internal func frontCamera()->Prism.OrbitCamera
{
    var result: #returntype
    result.distance    = 3
    result.sceneRadius = 1.4
    return result
}

// Draws `scene` from `frontCamera` into a target of `width` by `height` pixels and reads it.
func drawnFromFront(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, width, height: u32)->Pixel.Image fail
{
    try renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    let target = try gpu.createTarget({width: width, height: height})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, frontCamera(), target, {0, 0, 0, 1})
    return try Prism.readTarget(gpu, target)
}

// Draws `scene` from `frontCamera` into a square target `size` pixels wide and returns the
// gray levels of its middle row.
func middleRow(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, size: u32)->Array!{f32} fail
{
    let image = try drawnFromFront(gpu, renderer, scene, size, size)

    var result: #returntype
    for x in size
    {
        let color = image.pixelColor(cast(s32, x), cast(s32, size / 2))
        result.add((cast(f32, color.r) + cast(f32, color.g) + cast(f32, color.b)) / (3 * 255))
    }

    return result
}

// Rescales `row` so that the level at `low` reads 0 and the level at `high` reads 1.
func normalized(row: Array!{f32}, low, high: u32)->Array!{f32}
{
    var result: #returntype
    let black = row[low]
    let white = row[high]
    for value in row
    {
        result.add((value - black) / (white - black))
    }

    return result
}

// Returns the share of the width of `row` over which it rises from 10 to 90 percent.
func edgeSpread(row: Array!{f32})->f32
{
    var count = 0
    for value in row where value > 0.1 and value < 0.9
    {
        count += 1
    }

    return cast(f32, count) / cast(f32, row.count)
}

// Returns where `row` first crosses one half, in pixels from its left end, between pixel centers.
func edgePosition(row: Array!{f32})->f32
{
    for x in 1 until row.count
    {
        if row[x - 1] < 0.5 and row[x] >= 0.5
        {
            return cast(f32, x) - 0.5 + (0.5 - row[x - 1]) / (row[x] - row[x - 1])
        }
    }

    return -1
}

// Opens a renderer that shows linear values unchanged, scaled by `exposure`, lit by a uniform
// environment of radiance `sky`, so that what the slab reflects stays flat across the image.
func refractionRenderer(gpu: Prism.IDevice, exposure: f32 = 0.5, sky: f32 = 0.25, deferred = false)->Prism.Renderer fail
{
    var result = try Prism.Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: deferred})
    result.settings.solarSky.enabled = false
    result.settings.toneMapper       = .Clamp
    result.settings.exposure         = {exposure}

    const Width  = 16
    const Height = 8
    var image  = Pixel.Image.create(Width, Height, .RGBF32)
    let texels = cast([*] f32, image.pixels.storage())
    for index in Width * Height * 3
    {
        texels[index] = sky
    }

    try result.setEnvironment(image, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                      irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
    return result
}

// Rough transmission blurs the scene behind over the same share of the view at every resolution,
// one that grows with roughness; a smooth surface, or one whose index of refraction is that of
// air, does not blur it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu)

    func spread(gpu: Prism.IDevice, renderer: *Prism.Renderer, slab: Prism.Material, size: u32)->f32
    {
        var scene = refractingScene(slab)
        let row   = expect middleRow(gpu, renderer, ref scene, size)
        let quart = size / 4
        return edgeSpread(normalized(row, size / 2 - quart, size / 2 + quart))
    }

    let rough  = Prism.Material{metallic: 0, roughness: 0.7, transmission: 1}
    let small  = spread(gpu, ref renderer, rough, 128)
    let large  = spread(gpu, ref renderer, rough, 512)
    let smooth = spread(gpu, ref renderer, Prism.Material{metallic: 0, roughness: 0, transmission: 1}, 256)
    let air    = spread(gpu, ref renderer, Prism.Material{metallic: 0, roughness: 0.7, transmission: 1, ior: 1}, 256)

    // A lobe of roughness 0.7 spans (2^7 - 1) / 2^10 of the view, an eighth; read from the level
    // of detail that wide, a step rises over about four fifths of it.
    Swag.require(large > 0.075 and large < 0.125)
    Swag.require(Math.abs(small - large) <= 0.1 * large)
    Swag.require(smooth * 256 <= 2 and air * 256 <= 2)
}

// A bent ray leaving a volume sees the environment across empty pixels. A flat pane,
// a straight ray and an opaque wall must still show the black backdrop or the wall.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, 1, 0.6)
    renderer.settings.headlight = 0
    renderer.settings.samples   = 1

    func center(gpu: Prism.IDevice, renderer: *Prism.Renderer, angle, thickness: f32, wall: bool)->u8
    {
        var scene: Prism.Scene
        scene.materials.add(Prism.Material{metallic: 0, roughness: 0, transmission: 1, volume: {thickness: thickness}})
        addSquare(ref scene, 1, 0, 0, angle)
        if wall
        {
            scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
            addSquare(ref scene, 2, -1, 1)
        }

        return (expect drawnFromFront(gpu, renderer, ref scene, 128, 128)).pixelColor(64, 64).g
    }

    let angle    = Angle.fromDegrees(35).radians
    let bent     = center(gpu, ref renderer, angle, 0.5, false)
    let straight = center(gpu, ref renderer, 0, 0.5, false)
    let thin     = center(gpu, ref renderer, angle, 0, false)
    let blocked  = center(gpu, ref renderer, angle, 0.5, true)
    Swag.require(bent > 160 and straight < 90 and thin < 90 and blocked < 90)
}

// A volume refracts the scene behind by the path light takes through its thickness, which is
// given in the node's units: a slab turned away from the view shows the wall's edge where the
// refracted ray leaves it, the same with half the thickness under a node twice as large, and a
// thin wall does not move it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu)

    const Size      = 128
    const Thickness = 0.9_f32
    let angle = Angle.fromDegrees(35).radians

    func edge(gpu: Prism.IDevice, renderer: *Prism.Renderer, thickness, scale: f32, depthScale: f32 = 1)->f32
    {
        var slab = Prism.Material{metallic: 0, roughness: 0, transmission: 1}
        slab.volume.thickness = thickness
        var scene = refractingScene(slab, Angle.fromDegrees(35).radians, scale)
        scene.nodes[1].scale.z *= depthScale
        let row = expect middleRow(gpu, renderer, ref scene, Size)
        return edgePosition(normalized(row, Size / 4, Size * 3 / 4))
    }

    // The center of the view looks at the origin along -Z; the ray refracted there leaves the
    // volume at `exit`, which the forward pass projects to find what it shows.
    let normal    = Vector3{Math.sin(angle), 0, Math.cos(angle)}
    let incident  = Vector3{0, 0, -1}
    let eta       = 1 / 1.5_f32
    let cosine    = normal.dot(incident)
    let k         = 1 - eta * eta * (1 - cosine * cosine)
    let refracted = (incident * eta - normal * (eta * cosine + Math.sqrt(k))).normalized()
    let exit      = refracted * Thickness
    let camera    = frontCamera()
    let depth     = camera.distance - exit.z
    let shift     = exit.x / (depth * Math.tan(camera.verticalFov.radians * 0.5)) * Size / 2

    // The pixel at `x` shows the wall at `x + shift`, so the edge appears at the middle of the
    // view less `shift`.
    let thin   = edge(gpu, ref renderer, 0, 1)
    let thick  = edge(gpu, ref renderer, Thickness, 1)
    let scaled = edge(gpu, ref renderer, Thickness / 2, 2)
    Swag.require(Math.abs(thin - Size / 2) <= 1)
    Swag.require(shift < -5 and Math.abs(thick - (Size / 2 - shift)) <= 1.5)
    Swag.require(Math.abs(scaled - thick) <= 1)

    // Compress the slab along its rotated local Z axis. The refraction direction stays in
    // world space and only the distance traveled along it shrinks.
    const DepthScale = 0.25_f32
    let localX          = refracted.x * Math.cos(angle) - refracted.z * Math.sin(angle)
    let localZ          = normal.dot(refracted) / DepthScale
    let compressedExit  = exit / Math.sqrt(localX * localX + localZ * localZ)
    let compressedShift = compressedExit.x / ((camera.distance - compressedExit.z) * Math.tan(camera.verticalFov.radians * 0.5)) * Size / 2
    let compressed      = edge(gpu, ref renderer, Thickness, 1, DepthScale)
    Swag.require(Math.abs(compressed - (Size / 2 - compressedShift)) <= 1.5,
                 "a nonuniform node scale changes the direction of the refracted ray")
}

// A glass pane transmits the blend behind it, while the blend in front still composites over it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:   Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, sky: 0)
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {1, 0, 0, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 1, 0, 0.5}})
    scene.materials.add(Prism.Material{baseColor: {0.5, 0.5, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    addSquare(ref scene, 4, -1, 0)
    addSquare(ref scene, 0.32, -0.4, 1, translation: {-0.42, 0, 0})
    addSquare(ref scene, 0.32, 0.4, 2, translation: {0.42, 0, 0})
    let noPane = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)

    addSquare(ref scene, 1, 0, 3)
    let throughPane = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let behind      = throughPane.pixelColor(43, 64)
    let front       = throughPane.pixelColor(84, 64)
    let red         = noPane.pixelColor(43, 64).r
    let green       = noPane.pixelColor(84, 64).g
    Console.printf("alpha through glass: rear red % of %, front green % of %\n", behind.r, red, front.g, green)

    // The rear card has 0.5 opacity, the pane transmits 0.5 red, and exposure is 0.5.
    // sRGB maps the resulting linear value of 0.125 to about 99.
    Swag.require(red >= 135 and Math.abs(cast(s32, behind.r) - 99) <= 2 and behind.g < 3 and behind.b < 3)
    Swag.require(Math.abs(cast(s32, front.g) - cast(s32, green)) <= 2 and front.r < 3 and front.b < 3)
}

// A pane that crosses an alpha draw changes which part of the draw it transmits.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {1, 0, 0, 0.5}})
    scene.materials.add(Prism.Material{baseColor: {0.5, 0.5, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    addSquare(ref scene, 4, -1, 0)
    addSquare(ref scene, 1, 0, 1)
    addSquare(ref scene, 0.9, 0, 2, Angle.fromDegrees(35).radians)

    let image = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let left  = image.pixelColor(45, 64).r
    let right = image.pixelColor(83, 64).r
    Swag.require(Math.abs(cast(s32, left) - 99) <= 2 and Math.abs(cast(s32, right) - 137) <= 2,
                 "the pane must tint only the part of the alpha draw behind it")

    swap(ref scene.roots[1], ref scene.roots[2])
    let reordered = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    Swag.require(reordered.pixelColor(45, 64).r == left and reordered.pixelColor(83, 64).r == right)

    scene.materials[2].alphaMode   = .Mask
    scene.materials[2].baseColor.w = 0
    let cutout = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    Swag.require(cutout.pixelColor(45, 64).r == right and cutout.pixelColor(83, 64).r == right)
}

// Intersecting alpha surfaces sort by depth at each pixel. Far layers contribute once to
// the weighted tail, and opaque depth rejects fragments before they enter the capture.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().fragmentInt64Atomics or not gpu.features().r16FloatBlend
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples      = 1
    renderer.settings.drawsPerList = 1
    renderer.settings.balanceLists = false

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {1, 0, 0, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 1, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 1, 0, 0.5}})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 1, 0, 1, Angle.fromDegrees(26).radians)
    addSquare(ref scene, 1, 0, 2, Angle.fromDegrees(-26).radians)
    addSquare(ref scene, 1, -0.6, 3)
    addSquare(ref scene, 1, -0.8, 3)

    let image = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let left  = image.pixelColor(45, 64)
    let right = image.pixelColor(83, 64)
    Swag.require(Math.abs(cast(s32, left.r) - 137) <= 2 and Math.abs(cast(s32, left.b) - 99) <= 2)
    Swag.require(Math.abs(cast(s32, right.r) - 99) <= 2 and Math.abs(cast(s32, right.b) - 137) <= 2)
    Swag.require(Math.abs(cast(s32, left.g) - 86) <= 2 and Math.abs(cast(s32, right.g) - 86) <= 2)

    swap(ref scene.roots[1], ref scene.roots[4])
    swap(ref scene.roots[2], ref scene.roots[3])
    let reordered = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    Swag.require(reordered.pixelColor(45, 64) == left and reordered.pixelColor(83, 64) == right)
    Swag.require(reordered.pixelColor(64, 64) == image.pixelColor(64, 64))

    addSquare(ref scene, 0.18, 0.8, 0, translation: {-0.33, 0, 0})
    let covered = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let blocked = covered.pixelColor(45, 64)
    Swag.require(blocked.r == 0 and blocked.g == 0 and blocked.b == 0)
    Swag.require(covered.pixelColor(83, 64) == right)
}

// A clean installation uses the ordered alpha stages from its pack, or draws sorted
// transparency if a fixed stage or a capture permutation is absent.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let folder = cookDirectory()
    defer catch Directory.delete(folder, recurse: true)
    let baking = Path.combine(folder, "baking")
    let baked  = Path.combine(baking, "shaders")
    let empty  = Path.combine(folder, "empty")
    expect Directory.create(empty, recurse: true)

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {1, 0, 0, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 1, 0.5}})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 1, 0, 1, Angle.fromDegrees(26).radians)
    addSquare(ref scene, 1, 0, 2, Angle.fromDegrees(-26).radians)

    var reference, sorted: Pixel.Image
    var stagePacks: [2] String
    scope
    {
        let device = expect Prism.openVulkanDevice({validation: true, cacheDirectory: baking, bakedShaders: empty})
        defer closeTestDevice(device)
        let gpu: IDevice = device
        if not AlphaResources.supports(gpu.features(), 129, 129)
        {
            reportSkippedCase()
            return
        }

        var renderer = expect refractionRenderer(gpu, sky: 0)
        renderer.settings.samples = 1
        reference = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
        Swag.require(livePasses(ref renderer, "alpha resolve") == 1)

        var capture: ShaderTexts
        for index in cast(u32, renderer.pipelines.count())
        {
            let key = renderer.pipelines.key(index)
            if key.pass() == .AlphaCapture
            {
                capture = renderer.forwardShaders(key)
                break
            }
        }

        Swag.require(not capture.fragment.isEmpty())
        let clearText = (unwrap device.shaderStore()).specializeCompute(Renderer.AlphaClearShaders.compute.wholeText(),
                                                                        gpu.features().maxStorageBufferBytes,
                                                                        false)
        let stages: [2] ShaderTextSource = [{clearText, .Compute}, {capture.fragment.toString(), .Fragment}]
        let cache = shadersOf(device)
        for stage, index in stages
        {
            let registered = cache.register(stage, 0)
            stagePacks[index] = Path.combine(baked, Cook.Cache.fileName(ShaderCooker, registered.key))
            cache.unregister(registered.name)
            Swag.require(File.exists(stagePacks[index]))
        }

        let clear = renderer.alphaClearPipeline
        renderer.alphaClearPipeline = {}
        defer renderer.alphaClearPipeline = clear
        sorted = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
        Swag.require(sorted.pixels.toSlice() != reference.pixels.toSlice())
    }

    // Exercise synchronous and deferred capture creation when its material stage is missing.
    for mode in 4
    {
        let missing: string = mode == 0 ? "" : stagePacks[mode == 1 ? 0 : 1].toString()
        var saved: Array!{u8}
        if missing.count
        {
            saved = expect File.readAllBytes(missing)
            expect File.delete(missing)
        }

        defer
        {
            if missing.count
            {
                expect File.writeAllBytes(missing, saved.toSlice())
            }
        }

        let fresh  = Path.combine(folder, Format.toString("install-%", mode))
        let device = expect Prism.openVulkanDevice({validation: true, cacheDirectory: fresh, bakedShaders: baked, compileShaders: false})
        defer closeTestDevice(device)
        let gpu: IDevice = device
        var renderer = expect refractionRenderer(gpu, sky: 0, deferred: mode == 3)
        renderer.settings.samples = 1
        var replay = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
        if mode == 3
        {
            for _ in 4
            {
                device.waitForShaderCooks()
                device.publishCompletedPipelines()
                replay = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
            }
        }

        Swag.require(device.stats().shaderCompiles == 0 and device.stats().validationMessages == 0)
        Swag.require(livePasses(ref renderer, "alpha resolve") == (mode == 0 ? 1 : 0))
        Swag.require(replay.pixels.toSlice() == (mode == 0 ? reference.pixels.toSlice() : sorted.pixels.toSlice()))
    }
}

// Resolving an off-center alpha rectangle gives the same pixels as resolving the whole target.
// The extra transparent square expands the area without contributing any fragments.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().fragmentInt64Atomics or not gpu.features().r16FloatBlend
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {1, 0, 0, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 1, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 0, 0}})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.18, 0, 1, translation: {0.75, 0.55, 0})
    addSquare(ref scene, 0.21, -0.3, 2, translation: {0.7, 0.47, 0})
    let cropped = expect drawnFromFront(gpu, ref renderer, ref scene, 193, 127)
    Swag.require(livePasses(ref renderer, "alpha resolve") == 1)
    Swag.require(cropped.pixelColor(134, 35).r > 80)

    addSquare(ref scene, 4, 0, 3)
    let full = expect drawnFromFront(gpu, ref renderer, ref scene, 193, 127)
    Swag.require(cropped.pixels.toSlice() == full.pixels.toSlice())
}

// Two pairs cross on opposite sides of a tinted pane. The rear pair is tinted after it
// composites, while the nearer pair composites over the tint. A cutout removes the tint.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().fragmentInt64Atomics or not gpu.features().r16FloatBlend
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1
    let angle = Angle.fromDegrees(22).radians

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {1, 0, 0, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 1, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 1, 0, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 0, 0.5}})
    scene.materials.add(Prism.Material{baseColor: {0.5, 1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 1, -0.22, 1, angle)
    addSquare(ref scene, 1, -0.22, 2, -angle)
    addSquare(ref scene, 1, 0.22, 3, angle)
    addSquare(ref scene, 1, 0.22, 4, -angle)
    addSquare(ref scene, 0.9, 0, 5)

    let image = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let left  = image.pixelColor(45, 64)
    let right = image.pixelColor(83, 64)
    Swag.require(Math.abs(cast(s32, left.r) - 49) <= 2 and Math.abs(cast(s32, right.r) - 34) <= 2)
    Swag.require(Math.abs(cast(s32, left.g) - 137) <= 2 and Math.abs(cast(s32, right.g) - 99) <= 2)
    Swag.require(Math.abs(cast(s32, left.b) - 49) <= 2 and Math.abs(cast(s32, right.b) - 71) <= 2)

    swap(ref scene.roots[1], ref scene.roots[5])
    swap(ref scene.roots[2], ref scene.roots[4])
    let reordered = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    Swag.require(reordered.pixelColor(45, 64) == left and reordered.pixelColor(83, 64) == right)

    scene.materials[5].alphaMode   = .Mask
    scene.materials[5].baseColor.w = 0
    let cutout = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    scene.roots.removeAtOrdered(1)
    let withoutPane = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    Swag.require(cutout.pixelColor(45, 64) == withoutPane.pixelColor(45, 64))
    Swag.require(cutout.pixelColor(83, 64) == withoutPane.pixelColor(83, 64))
}

// A refracted ray can leave the pane silhouette. The transmission copy keeps wholly
// rearward alpha draws there, even when other draws are split on the pane depth.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().fragmentInt64Atomics or not gpu.features().r16FloatBlend
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {1, 0, 0, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 0, 0.5}})
    var glass = Prism.Material{metallic: 0, roughness: 0, transmission: 1}
    glass.volume.thickness = 0.9
    scene.materials.add(glass)
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.16, -1, 1, translation: {-0.45, 0, 0})
    addSquare(ref scene, 0.28, 0, 3, Angle.fromDegrees(35).radians)
    let separated = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let refracted = separated.pixelColor(55, 64)
    Swag.require(refracted.r > 100)

    addSquare(ref scene, 0.15, 0.04, 2, translation: {0.12, 0, 0})
    let overlapping = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    Swag.require(overlapping.pixelColor(55, 64) == refracted)
}

// Two panes in different draws transmit in depth order where they overlap. A narrow
// opaque card between the panes hides the rear tint locally while the front tint remains.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 1, 1, 1}})
    scene.materials.add(Prism.Material{baseColor: {0.5, 1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    scene.materials.add(Prism.Material{baseColor: {0.8, 1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.64, -0.22, 1, translation: {-0.33, 0, 0})
    addSquare(ref scene, 0.64, 0.22, 2, translation: {0.33, 0, 0})

    let image = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let rear  = image.pixelColor(37, 64).r
    let both  = image.pixelColor(64, 64).r
    let front = image.pixelColor(91, 64).r
    Swag.require(Math.abs(cast(s32, rear) - 137) <= 2)
    Swag.require(Math.abs(cast(s32, both) - 124) <= 2)
    Swag.require(Math.abs(cast(s32, front) - 170) <= 2)

    swap(ref scene.roots[1], ref scene.roots[2])
    let reversed = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    Swag.require(reversed.pixelColor(37, 64).r == rear and
                 reversed.pixelColor(64, 64).r == both and
                 reversed.pixelColor(91, 64).r == front)

    addSquare(ref scene, 0.09, 0, 0)
    let occluded = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    Swag.require(occluded.pixelColor(64, 64).r == front)
}

// A small pair of crossing panes retains both tints when the full-size depth
// image would exceed the budget. The oblique panes exercise cropped depth
// interpolation on both sides of their crossing.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, preparePipelines: false,
                                                      brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings = {toneMapper: .Clamp, samples: 1, exposure: {0.5}, shadows: {enabled: false},
                         solarSky: {enabled: false}, environmentIntensity: 0, resolution: {maxPixels: 0, maxScale: 1}}
    renderer.settings.globalIllumination.enabled = false
    renderer.settings.tracedReflections.enabled  = false
    renderer.settings.screenSpace.enabled       = false
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 1, 1, 1}})
    scene.materials.add(Prism.Material{baseColor: {0.3, 1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    scene.materials.add(Prism.Material{baseColor: {1, 0.42, 0.3, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.73, -0.15, 1, Angle.fromDegrees(-38).radians, translation: {-0.29, 0, 0})
    addSquare(ref scene, 0.68, 0.17, 2, Angle.fromDegrees(39).radians, translation: {0.27, 0, 0})

    const Width  = 2048_u32
    const Height = 1088_u32
    let small = expect drawnFromFront(gpu, ref renderer, ref scene, Width / 2, Height / 2)
    let tint  = small.pixelColor(cast(s32, Width / 4), cast(s32, Height / 4))
    Swag.require(tint.r < 124 and tint.g < 141 and tint.b < 124, "both panes tint the reference")
    let large = expect drawnFromFront(gpu, ref renderer, ref scene, Width, Height)
    var pixels: u64
    for resource in renderer.graph.resources where resource.name == "pane depth"
    {
        pixels = cast(u64, resource.textureDesc.width) * resource.textureDesc.height
        Swag.check(resource.textureDesc.width < Width and resource.textureDesc.height < Height)
    }

    Console.printf("Cropped pane depth % pixels for a % by % target\n", pixels, Width, Height)
    Swag.check(pixels > 0 and pixels * 4 <= 8 * 1024 * 1024, "pane depth must fit its existing budget")
    Swag.check(livePasses(ref renderer, "rear glass") == 1, "an over-budget full view drops the rear pane")

    var misses: u32
    for y in cast(s32, Height / 2) - 24 to cast(s32, Height / 2) + 24
    {
        for x in cast(s32, Width / 2) - 52 to cast(s32, Width / 2) + 52
        {
            let at = large.pixelColor(x, y)
            misses += Math.abs(cast(s32, at.r) - cast(s32, tint.r)) > 2 or
                      Math.abs(cast(s32, at.g) - cast(s32, tint.g)) > 2 or
                      Math.abs(cast(s32, at.b) - cast(s32, tint.b)) > 2 ? 1 : 0
        }
    }

    Swag.check(misses <= 4, "the cropped depth drops or duplicates glass within the overlap")
    Swag.check(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// White alpha cards between differently tinted panes receive only the front tint. Cards
// behind, in front of, and outside the footprint of the rear pane exercise the other intervals.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().sampledDepth or
       not gpu.features().fragmentInt64Atomics or
       not gpu.features().r16FloatBlend
    {
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 1, 1, 1}})
    scene.materials.add(Prism.Material{baseColor: {0.25, 1, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    scene.materials.add(Prism.Material{baseColor: {1, 0.25, 1, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {1, 1, 1, 0.5}})
    scene.materials.add(Prism.Material{unlit: true, alphaMode: .Blend, baseColor: {0, 0, 0, 0.5}})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 0.69, -0.24, 1)
    addSquare(ref scene, 1.05, 0.24, 2)
    addSquare(ref scene, 0.13, -0.55, 4, translation: {-0.37, 0, 0})
    addSquare(ref scene, 0.13, 0, 3)
    addSquare(ref scene, 0.13, 0.52, 3, translation: {0.33, 0, 0})
    addSquare(ref scene, 0.13, -0.05, 4, translation: {0.89, 0, 0})

    let image = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let samples:       [4] s32 = [48, 64, 85, 109]
    let expectedRed:   [4] s32 = [71, 152, 152, 137]
    let expectedGreen: [4] s32 = [71, 99, 152, 71]
    let expectedBlue:  [4] s32 = [137, 188, 188, 137]
    for x, index in samples
    {
        let color = image.pixelColor(x, 64)
        Swag.require(Math.abs(cast(s32, color.r) - expectedRed[index]) <= 2)
        Swag.require(Math.abs(cast(s32, color.g) - expectedGreen[index]) <= 2)
        Swag.require(Math.abs(cast(s32, color.b) - expectedBlue[index]) <= 2)
    }

    for index in scene.roots.count / 2
    {
        swap(ref scene.roots[index], ref scene.roots[scene.roots.count - 1 - index])
    }

    let reversed = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    for x in samples
    {
        Swag.require(reversed.pixelColor(x, 64) == image.pixelColor(x, 64))
    }
}

// A rough foreground pane can sample across the refresh boundary and from coarser mips of
// odd-sized images. A regional refresh produces the same radiance as rebuilding the copy.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1
    let refresh = renderer.transmissionRefreshPipeline
    if not refresh.isValid()
    {
        return
    }

    var front = Prism.Material{metallic: 0, roughness: 0.6, transmission: 1}
    front.volume.thickness = 0.4
    var scene = refractingScene(front, Angle.fromDegrees(13).radians)
    scene.nodes[1].scale = {0.64, 0.64, 0.64}
    scene.materials.add(Prism.Material{baseColor: {0.6, 0.9, 0.7, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1})
    addSquare(ref scene, 0.55, -0.3, 2, translation: {-0.21, 0.13, 0})

    let updated = expect drawnFromFront(gpu, ref renderer, ref scene, 131, 127)
    Swag.require(livePasses(ref renderer, "transmission refresh") == 1)
    renderer.transmissionRefreshPipeline = {}
    defer renderer.transmissionRefreshPipeline = refresh
    let complete = expect drawnFromFront(gpu, ref renderer, ref scene, 131, 127)
    Swag.require(livePasses(ref renderer, "transmission copy") == 1)
    Swag.require(updated.pixels.toSlice() == complete.pixels.toSlice())
}

// An oblique, nonuniformly scaled volume gives its dispersed rays different path lengths.
// With spectrally neutral absorption, the longer paths through the slab transmit less light.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:   Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, sky: 0)
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true})
    var slab = Prism.Material{metallic: 0, roughness: 0, transmission: 1, dispersion: 16}
    slab.volume = {thickness: 0.9, attenuationDistance: 0.4, attenuationColor: {0.25, 0.25, 0.25}}
    scene.materials.add(slab)
    addSquare(ref scene, 4, -1.5, 0)
    addSquare(ref scene, 1, 0, 1, Angle.fromDegrees(35).radians)
    scene.nodes[1].scale = {0.25, 1, 2}

    let image = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let color = image.pixelColor(64, 64)
    Swag.require(cast(s32, color.r) - color.g > 4 and cast(s32, color.g) - color.b > 4,
                 "the dispersed channels share the attenuation of the same ray")
}

// The wall fills the view but the tilted slab refracts past its left edge. Such a ray uses
// the environment rather than stretching the last visible column of the wall into the glass.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:   Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, sky: 0)
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true})
    var slab = Prism.Material{metallic: 0, roughness: 0, transmission: 1}
    slab.volume.thickness = 2.5
    scene.materials.add(slab)
    addSquare(ref scene, 4, -1.5, 0)
    addSquare(ref scene, 1.5, 0, 1, Angle.fromDegrees(65).radians)

    let image   = expect drawnFromFront(gpu, ref renderer, ref scene, 129, 129)
    let outside = image.pixelColor(20, 64)
    let inside  = image.pixelColor(69, 64)
    Swag.require(outside.r < 5 and inside.r > 100,
                 "the refraction stretches a screen edge where the ray leaves the view")
}

// Baked ambient occlusion on a glass sheet describes light arriving at its surface. A white
// object behind the sheet retains its radiance even where the sheet's occlusion map is black.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, sky: 0)
    var scene    = refractingScene(Prism.Material{metallic: 0, roughness: 0, transmission: 1})

    const Size   = 128_u32
    const Sample = Size * 3 / 4
    let clear         = expect middleRow(gpu, ref renderer, ref scene, Size)
    let texel: [4] u8 = [0, 0, 0, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, texel))
    scene.textures.add(Prism.Texture{image: 1, sampler: 0})
    scene.materials[1].setTexture(.Occlusion, {texture: 1})
    scene.materials[1].occlusionStrength = 1
    let occluded = expect middleRow(gpu, ref renderer, ref scene, Size)
    Swag.require(clear[Sample] > 0.5 and Math.abs(occluded[Sample] - clear[Sample]) <= 1 / 255_f32,
                 "ambient occlusion on the glass darkens the scene behind it")
}

// A red foreground card is visible in the camera but is closer than the glass. Its image must
// not appear where the refracted view of the white wall overlaps its projection.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, 1, 0)
    with ref renderer.settings.screenSpace
    {
        .enabled = true
        .occlusion.enabled   = false
        .reflections.enabled = false
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 1, 1, 1}})
    scene.materials.add(Prism.Material{metallic: 0, roughness: 0, transmission: 1, volume: {thickness: 1.4}})
    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 0, 0, 1}})
    addSquare(ref scene, 4, -2, 0)
    addSquare(ref scene, 1.6, 0, 1, Angle.fromDegrees(65).radians)

    const Size = 128
    let wall = expect drawnFromFront(gpu, ref renderer, ref scene, Size, Size)
    addSquare(ref scene, 0.10, 0, 2, translation: {-0.28, 0, 1.2})
    let withCard = expect drawnFromFront(gpu, ref renderer, ref scene, Size, Size)
    let card     = withCard.pixelColor(40, 64)
    Swag.require(card.r > 200 and card.g < 5 and wall.pixelColor(64, 64).g > 100)
    var fringe: s32
    for x in 54 until 92
    {
        let expected = cast(s32, wall.pixelColor(x, 64).g)
        let actual   = cast(s32, withCard.pixelColor(x, 64).g)
        fringe = Math.max(fringe, Math.abs(actual - expected))
    }

    Console.printf("foreground refraction fringe: %\n", fringe)
    Swag.require(fringe <= 2, "the glass filter pulls in the colour of the foreground card")

    scene.nodes[2].translation = {-0.67, 0, -1.35}
    let behindGlass = (expect drawnFromFront(gpu, ref renderer, ref scene, Size, Size)).pixelColor(64, 64)
    Swag.require(behindGlass.r > 200 and behindGlass.g < 5,
                 "the glass misses the card behind its exit point")
}

func glassPanelScene(roughness: f32)->Prism.Scene
{
    var result: #returntype
    result.materials.add(Prism.Material{metallic: 0, roughness: roughness, transmission: 1})
    result.materials.add(Prism.Material{unlit: true, baseColor: {1, 0, 0, 1}})
    addSquare(ref result, 1, 0, 0, Angle.fromDegrees(35).radians)
    addSquare(ref result, 0.5, 0, 1, Angle.fromDegrees(-90).radians, translation: {2.1, 0, 0.76})
    return result
}

// A tilted glass sheet reflects an off-screen red panel. The panel cannot enter the opaque scene
// copy and the setting for traced reflections controls whether the glass sees it.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    with ref renderer.settings.screenSpace
    {
        .enabled = true
        .occlusion.enabled   = false
        .reflections.enabled = false
    }

    var scene   = glassPanelScene(0)
    let without = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    renderer.settings.tracedReflections.enabled = true
    let withReflection = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    let dark = without.pixelColor(64, 64)
    let lit  = withReflection.pixelColor(64, 64)
    Swag.require(dark.r < 3 and lit.r > 20 and lit.g < 3 and lit.b < 3,
                 "the glass misses the red panel in its reflection")

    // Both films cross the camera rays to the glass, beyond the red panel on the reflected rays.
    // They attenuate the reflection when composited in front, by their product in linear light.
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 0.5}, alphaMode: .Blend})
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 0.25}, alphaMode: .Blend})
    let tilt = Angle.fromDegrees(15).radians
    addSquare(ref scene, 0.2, 0, 2, tilt, translation: {0, 0, 1.65})
    addSquare(ref scene, 0.25, 0, 3, -tilt, translation: {0, 0, 1.6})
    let layered = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    swap(ref scene.roots[2], ref scene.roots[3])
    let reversed = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    for y in 58_s32 until 70
    {
        for x in 58_s32 until 70
        {
            let reflected = withReflection.pixelColor(x, y).toLinear()
            let expected  = Pixel.Color.fromLinear({reflected.x * 0.375, 0, 0, 1})
            let actual    = layered.pixelColor(x, y)
            Swag.require(Math.abs(cast(s32, actual.r) - cast(s32, expected.r)) <= 2,
                         "the alpha films attenuate the glass reflection more than their combined coverage")
            Swag.require(actual == reversed.pixelColor(x, y), "submission order changes the reflection through the films")
        }
    }

    for _ in 2
    {
        scene.roots.removeBack()
    }

    scene.materials[0].roughness = 0.18
    let frosted = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Swag.require(frosted.r > 20 and frosted.g < 3 and frosted.b < 3,
                 "the rough glass misses the red panel in its reflection")
    scene.materials[0].roughness = 0

    // At the right edge, the small pane uses a cropped grid whose last workgroup is partial.
    const Width  = 127
    const Height = 129
    scene.nodes[0].translation = {1.15, 0.22, 0}
    scene.nodes[0].scale       = {0.18, 0.18, 0.18}
    scene.nodes[1].translation = {2.8, 0.33, -0.03}
    let camera  = frontCamera()
    let extent  = camera.distance * Math.tan(camera.verticalFov.radians * 0.5)
    let x       = cast(s32, (1 + scene.nodes[0].translation.x / (extent * Width / Height)) * 0.5 * Width)
    let y       = cast(s32, (1 - scene.nodes[0].translation.y / extent) * 0.5 * Height)
    let cropped = (expect drawnFromFront(gpu, ref renderer, ref scene, Width, Height)).pixelColor(x, y)
    Swag.require(cropped.r > 20 and cropped.g < 3 and cropped.b < 3,
                 "the cropped reflection grid loses the panel at the edge of the view")
}

// The off-screen panel is visible through thin sheets on the reflected leg of the ray.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1
    renderer.settings.tracedReflections.enabled = true
    with ref renderer.settings.screenSpace
    {
        .enabled             = true
        .occlusion.enabled   = false
        .reflections.enabled = false
        .diffuse.enabled     = false
    }

    var scene  = glassPanelScene(0)
    let direct = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    scene.materials.add(Prism.Material{baseColor: {0.25, 0.7, 1, 1}, metallic: 0, roughness: 0, transmission: 1})
    addSquare(ref scene, 0.28, 0, 2, Angle.fromDegrees(-90).radians, translation: {1.05, 0, 0.38})
    let tinted = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    Swag.require(direct.x > 0.01 and tinted.x > 0.18 * direct.x and tinted.x < 0.29 * direct.x,
                 "the glass reflection loses the panel or its tint through the second pane")

    scene.materials.add(Prism.Material{baseColor: {0.75, 0.4, 0.8, 1}, metallic: 0, roughness: 0, transmission: 1})
    addSquare(ref scene, 0.28, 0, 3, Angle.fromDegrees(-90).radians, translation: {1.4, 0, 0.51})
    let stacked       = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    let stackedLinear = stacked.toLinear()
    Swag.require(stackedLinear.x > 0.60 * tinted.x and stackedLinear.x < 0.82 * tinted.x,
                 "the reflection loses the panel or its combined tint through two thin sheets")
    swap(ref scene.roots[2], ref scene.roots[3])
    let reversed = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Swag.require(reversed == stacked, "submission order changes the tint of the two thin sheets")
    swap(ref scene.roots[2], ref scene.roots[3])

    addSquare(ref scene, 0.28, 0, 2, Angle.fromDegrees(-90).radians, translation: {1.7, 0, 0.62})
    let capped = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Swag.require(capped.r < 3, "the glass reflection omits a sheet beyond its transmission budget")
    scene.roots.removeBack()

    scene.nodes[3].translation = {2.6, 0, 0.95}
    let firstOnly = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    Swag.require(Math.abs(firstOnly.x - tinted.x) < 0.002, "a second sheet beyond the hit changes its tint")
    scene.roots.removeBack()

    scene.materials[2].transmission = 0
    let blocked = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Swag.require(blocked.r < 3, "the glass reflection sees the panel through an opaque surface")

    scene.materials[2].transmission = 1
    scene.nodes[2].translation      = {2.6, 0, 0.95}
    let beyond = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    Swag.require(Math.abs(direct.x - beyond.x) < 0.003,
                 "a pane behind the reflected panel changes its radiance")
    Swag.require(device.stats().stateMismatches == 0)
}

// The reflection composes off-screen films in their depth order, at every covered sample.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.samples = 1
    renderer.settings.tracedReflections.enabled = true
    with ref renderer.settings.screenSpace
    {
        .enabled             = true
        .occlusion.enabled   = false
        .reflections.enabled = false
        .diffuse.enabled     = false
    }

    var scene = glassPanelScene(0)
    scene.materials[1].baseColor = {1, 1, 1, 1}
    let white = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    let side  = Angle.fromDegrees(-90).radians
    let near  = Vector3{1.05, 0, 0.38}
    let far   = Vector3{1.4, 0, 0.51}
    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 0, 0, 0.5}, alphaMode: .Blend})
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 1, 0.25}, alphaMode: .Blend})
    addSquare(ref scene, 0.20, 0, 2, side, translation: near)
    addSquare(ref scene, 0.20, 0, 3, side, translation: far)
    let redFirst = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    for y in 62_s32 until 67
    {
        for x in 62_s32 until 67
        {
            let open    = white.pixelColor(x, y).toLinear().x
            let layered = redFirst.pixelColor(x, y).toLinear()
            Swag.require(open > 0.01 and
                         Math.abs(layered.x - 0.875 * open) < 0.002 and
                         Math.abs(layered.y - 0.375 * open) < 0.002 and
                         Math.abs(layered.z - 0.5 * open) < 0.002,
                         "the reflection must blend both films without binary coverage noise")
        }
    }

    scene.roots.swap(2, 3)
    let reversed = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    Swag.require(redFirst.pixels.toSlice() == reversed.pixels.toSlice(),
                 "submission order changes the composition of films in the reflection")
    scene.nodes[2].translation = far
    scene.nodes[3].translation = near
    let blueFirst = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    let open      = white.pixelColor(64, 64).toLinear().x
    Swag.require(Math.abs(blueFirst.x - 0.75 * open) < 0.002 and
                 Math.abs(blueFirst.y - 0.375 * open) < 0.002 and
                 Math.abs(blueFirst.z - 0.625 * open) < 0.002,
                 "the reflection ignores a change in the films' physical depth order")

    scene.materials[3] = {baseColor: {0.25, 0.6, 0.8, 1}, metallic: 0, roughness: 0, transmission: 1}
    let glassFirst = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    scene.nodes[2].translation = near
    scene.nodes[3].translation = far
    let filmFirst = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    Swag.require(glassFirst.x > 0.18 * open and
                 filmFirst.x > glassFirst.x + 0.30 * open and
                 Math.abs(filmFirst.y - glassFirst.y) < 0.002 and
                 Math.abs(filmFirst.z - glassFirst.z) < 0.002,
                 "glass must tint the films behind it on the reflected path")
}

// A reflection can disappear when its target moves even though camera and glass stay fixed.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.TracedReflections.supports(gpu.features()) or not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0, deferred: true)
    renderer.settings.samples = 1
    renderer.settings.tracedReflections.enabled = true
    with ref renderer.settings.screenSpace
    {
        .enabled              = true
        .occlusion.enabled    = false
        .reflections.enabled  = false
        .diffuse.enabled      = false
        .antiAliasing.enabled = true
    }

    let scene = glassPanelScene(0.18)
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 128, height: 128})
    defer gpu.destroyTarget(target)
    let camera = frontCamera()
    Prism.GlassReflectionPass.preparePipelines(device)
    device.waitForShaderCooks()
    let spatial = Gpu.Diagnostics.findBuiltCompute(device, "glassreflections.spatial.comp")

    let pending = spatial
    scope
    {
        Gpu.Diagnostics.setComputeBuilt(device, pending, false)
        defer Gpu.Diagnostics.setComputeBuilt(device, pending, true)

        // Let the trace and material pipelines settle while the spatial filter stays pending.
        for _ in 6
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            device.waitForShaderCooks()
            device.publishCompletedPipelines()
        }

        let before = device.stats()
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let raw   = (expect Prism.readTarget(gpu, target)).pixelColor(64, 64)
        let after = device.stats()
        Swag.require(raw.r > 20 and livePasses(ref renderer, "glass reflections") == 1)
        Swag.require(livePasses(ref renderer, "glass reflection history") == 0)
        Swag.require(livePasses(ref renderer, "glass reflection filter") == 0)
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
    }

    for _ in 12
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let reflected = (expect Prism.readTarget(gpu, target)).pixelColor(64, 64)
    Swag.require(reflected.r > 20 and livePasses(ref renderer, "glass reflection history") == 1)
    Swag.require(livePasses(ref renderer, "glass reflection filter") == 1)

    let panel     = world.instanceOf(1)
    var transform = world.transform(panel)
    transform.m[3, 0] += 20
    world.setTransform(panel, transform)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let moved = (expect Prism.readTarget(gpu, target)).pixelColor(64, 64)
    Swag.require(moved.r < reflected.r / 3, "the rough glass retains the reflection of a departed panel")
    Swag.require(device.stats().stateMismatches == 0)
}

// A filtered cell combines radiance and coverage on a single plane. A different placement or
// a discontinuity inside the same placement leaves the cell for the forward depth test.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not gpu.features().storageTextures
    {
        reportSkippedCase()
        return
    }

    const Width  = 9_u32
    const Height = 3_u32

    // The lower half holds depth and the upper half holds -1 minus coverage.
    let miss    = cast #bit (f32, 0xBC00_3C00_u32)
    let full    = cast #bit (f32, 0xC000_3C00_u32)
    let partial = cast #bit (f32, 0xBE00_3C00_u32)
    let far     = cast #bit (f32, 0xC000_4000_u32)
    var radiance:   [Width * Height * 4] f32
    var placements: [Width * Height] f32
    for cell in Width * Height
    {
        radiance[cell * 4 + 3] = miss
        placements[cell]       = 1
    }

    radiance[(Width + 1) * 4]     = 8
    radiance[(Width + 1) * 4 + 3] = full
    radiance[(Width + 2) * 4 + 2] = 4
    radiance[(Width + 2) * 4 + 3] = partial
    placements[Width + 5]         = 2
    radiance[(Width + 5) * 4 + 1] = 8
    radiance[(Width + 5) * 4 + 3] = full
    radiance[(Width + 8) * 4 + 1] = 8
    radiance[(Width + 8) * 4 + 3] = far

    let samples = expect gpu.createTexture({width: Width, height: Height, format: .Rgba32Float, mipmaps: false}, bytesOf(radiance))
    defer gpu.destroyTexture(samples)
    let identities = expect gpu.createTexture({width: Width, height: Height, format: .R32Float, mipmaps: false}, bytesOf(placements))
    defer gpu.destroyTexture(identities)
    let filtered = expect gpu.createTexture({width: Width, height: Height, format: .Rgba16Float, mipmaps: false, storage: true}, [])
    defer gpu.destroyTexture(filtered)
    let depth = expect gpu.createTexture({width: Width, height: Height, format: .R32Float, mipmaps: false, storage: true}, [])
    defer gpu.destroyTexture(depth)
    let sampleEntry = expect gpu.createTextureDescriptor(samples)
    defer gpu.destroyDescriptor(sampleEntry)
    let identityEntry = expect gpu.createTextureDescriptor(identities)
    defer gpu.destroyDescriptor(identityEntry)
    let filteredEntry = expect gpu.createStorageTextureDescriptor(filtered, 0)
    defer gpu.destroyDescriptor(filteredEntry)
    let depthEntry = expect gpu.createStorageTextureDescriptor(depth, 0)
    defer gpu.destroyDescriptor(depthEntry)
    let pipeline = expect Prism.GlassReflectionPass.createSpatialPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)

    var commands: Prism.CommandList
    commands.barrier(Prism.Barrier.ofTexture(filtered, .ShaderRead, .ShaderWrite))
    commands.barrier(Prism.Barrier.ofTexture(depth, .ShaderRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(Prism.Shading.GlassSpatialPush{sampleEntry.index, identityEntry.index, filteredEntry.index, depthEntry.index})
    commands.dispatch(2)
    commands.barrier(Prism.Barrier.ofTexture(filtered, .ShaderWrite, .ShaderRead))
    commands.barrier(Prism.Barrier.ofTexture(depth, .ShaderWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    let color  = expect Prism.readTexture(gpu, {filtered})
    let guides = expect Prism.readTexture(gpu, {depth})
    requireTexel(color, 1, 1, {2, 0, 0.5, 0.3125})
    Swag.require(texelAt(guides, 1, 1).x == 1)
    Swag.require(texelAt(guides, 4, 1).x == 0 and texelAt(guides, 7, 1).x == 0)
    Swag.require(texelAt(guides, 0, 1).x == 0, "the filter must leave cropped footprints to the forward pass")
    Swag.require(device.stats().stateMismatches == 0)
}

// The window reflects the direct light on a panel that lies outside the camera's view.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.headlight = 0
    renderer.settings.tracedReflections.enabled = true
    with ref renderer.settings.screenSpace
    {
        .enabled = true
        .occlusion.enabled   = false
        .reflections.enabled = false
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{metallic: 0, roughness: 0, transmission: 1})
    scene.materials.add(Prism.Material{metallic: 0, roughness: 1, baseColor: {1, 0, 0, 1}})
    let blocker = Prism.Material{metallic: 0, roughness: 1, baseColor: {0, 0, 0, 1}, doubleSided: true}
    let thin    = Prism.Material{metallic: 0, roughness: 0, baseColor: {0.25, 0.7, 1, 1}, transmission: 1, doubleSided: true}
    scene.materials.add(blocker)
    let side = Angle.fromDegrees(-90).radians
    addSquare(ref scene, 1, 0, 0, Angle.fromDegrees(35).radians)
    addSquare(ref scene, 0.5, 0, 1, side, translation: {2.1, 0, 0.76})

    let dark = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 8})
    let source = cast(u32, scene.nodes.count)
    scene.roots.add(source)
    scene.nodes.add(Prism.Node{light: 0, rotation: Quaternion.fromAxisAngle({0, 1, 0}, side)})
    let lit = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)

    // Intercept the light without intersecting the ray from the window to the panel.
    addSquare(ref scene, 0.13, 0, 2, side, translation: {1.4, 0, 0.76})
    let shadowed = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Console.printf("reflected directional light: dark %, lit %, shadowed %\n", dark.r, lit.r, shadowed.r)
    Swag.require(dark.r < 3 and lit.r > 30 and lit.r > lit.g * 3 and lit.r > lit.b * 3,
                 "direct light on the off-screen panel is missing from the glass reflection")
    Swag.require(shadowed.r < lit.r / 3, "the glass reflection misses the shadow on the panel")

    scene.materials[2] = thin
    let sunThroughGlass = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    let sunOpen         = lit.toLinear()
    Swag.require(sunThroughGlass.x > 0.18 * sunOpen.x and sunThroughGlass.x < 0.30 * sunOpen.x,
                 "a thin sheet on the sunlight path loses the reflected panel or its tint")

    scene.nodes[source + 1].translation.y = 2
    scene.nodes[source].translation       = {0.85, 0, 0.76}
    scene.lights[0] = Prism.Light{kind: .Point, intensity: 25, range: 3.5}
    let pointImage = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    let point      = pointImage.pixelColor(64, 64)
    Swag.require(point.r > 30 and point.r > point.g * 3 and point.r > point.b * 3,
                 "the glass reflection misses the local light on the off-screen panel")

    scene.nodes[source + 1].translation.y = 0
    let pointThroughGlass = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    let pointOpen         = point.toLinear()
    Swag.require(pointThroughGlass.x > 0.18 * pointOpen.x and pointThroughGlass.x < 0.30 * pointOpen.x,
                 "a thin sheet on the point-light path loses the reflected panel or its tint")

    // This sheet crosses only the reflected ray. Its tint combines with the light's tint.
    addSquare(ref scene, 0.20, 0, 2, side, translation: {1.05, 0, 0.38})
    let twoPaths = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    Swag.require(twoPaths.x > 0.15 * pointThroughGlass.x and twoPaths.x < 0.34 * pointThroughGlass.x,
                 "the thin glass on the light path replaces the tint on the reflected path")
    scene.roots.removeBack()

    addSquare(ref scene, 0.10, 0, 2, side, translation: {1.65, 0, 0.76})
    let twoFilters = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear()
    Console.printf("reflected red through light filters: clear %, one %, two %\n", pointOpen.x, pointThroughGlass.x, twoFilters.x)
    Swag.require(twoFilters.x > 0.15 * pointThroughGlass.x and twoFilters.x < 0.32 * pointThroughGlass.x,
                 "the point-light shadow ray loses one of the two thin sheets")
    addSquare(ref scene, 0.09, 0, 2, side, translation: {1.51, 0, 0.76})
    let beyondBudget = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Swag.require(beyondBudget.r < 3, "the shadow ray leaks light past its thin-sheet budget")
    scene.roots.removeBack()
    scene.roots.removeBack()

    // Coverage attenuates the reflected light at every sample of the shadow.
    let film = Prism.Material{metallic: 0, roughness: 1, baseColor: {0, 0, 0, 0.5}, alphaMode: .Blend, doubleSided: true}
    scene.materials[2] = film
    let halfShadow = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    for y in 62 until 67
    {
        for x in 62 until 67
        {
            let clear    = pointImage.pixelColor(x, y).toLinear().x
            let filtered = halfShadow.pixelColor(x, y).toLinear().x
            Swag.require(clear > 0.01 and filtered > 0.44 * clear and filtered < 0.56 * clear,
                         "the alpha film must shade the reflection without binary coverage noise")
        }
    }

    scene.materials.add(film)
    scene.materials[3].baseColor.w = 0.25
    addSquare(ref scene, 0.10, 0, 3, side, translation: {1.65, 0, 0.76})
    let layeredShadow = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    let layers        = layeredShadow.pixelColor(64, 64).toLinear().x
    Swag.require(layers > 0.32 * pointOpen.x and layers < 0.43 * pointOpen.x,
                 "independent alpha films must multiply the uncovered fractions")
    scene.roots.swap(source + 1, source + 2)
    let reversed = expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)
    Swag.require(layeredShadow.pixels.toSlice() == reversed.pixels.toSlice(),
                 "the order of alpha shadow casters changes the reflected image")
    scene.roots.swap(source + 1, source + 2)

    scene.materials[2] = thin
    let mixed = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64).toLinear().x
    Swag.require(mixed > 0.62 * pointThroughGlass.x and mixed < 0.86 * pointThroughGlass.x,
                 "a film and a thin glass filter must both attenuate the light in the reflection")
    scene.roots.removeBack()

    scene.materials[2] = blocker
    scene.nodes[source + 1].translation.y = 2

    // A range bound must keep an unlimited light even when the same leaf holds a finite light.
    let shortLight = cast(u32, scene.lights.count)
    scene.lights.add(Prism.Light{kind: .Point, intensity: 25, range: 0.25})
    scene.roots.add(cast(u32, scene.nodes.count))
    scene.nodes.add(Prism.Node{light: shortLight, translation: scene.nodes[source].translation})
    scene.lights[0].range = 0.25
    let outside = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    scene.lights[0].range = 0
    let unlimited = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Swag.require(outside.r < 3 and unlimited.r >= point.r, "the glass reflection uses the wrong light range")
    scene.lights[0].range = 3.5

    // The local source is after the remote sources in submission order, beyond the search budget.
    scene.roots.swap(1, 2)
    for light in 24
    {
        let index = cast(u32, scene.lights.count)
        scene.lights.add(Prism.Light{kind: .Point, intensity: 25, range: 2})
        let node = cast(u32, scene.nodes.count)
        scene.roots.insertAt(0, node)
        scene.nodes.add(Prism.Node{light: index, translation: {10 + cast(f32, light) * 3, 0, -11}})
    }

    let crowded = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Swag.require(point == crowded, "remote lights change the nearby point light in the glass reflection")

    scene.lights[0].kind = .Spot
    let spot = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    scene.nodes[source + 1].translation.y = 0
    let spotShadow = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Swag.require(spot.r > 30 and spotShadow.r < spot.r / 3, "the glass reflection misses the spot light or its shadow")
}

// Suppress the reflected lobe to isolate direct transmission through a rough thin pane.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, sky: 0)
    renderer.settings.headlight       = 0
    renderer.settings.shadows.enabled = false

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{metallic: 0, roughness: 0.24, transmission: 1, specular: {factor: 0}})
    addSquare(ref scene, 1, 0, 0)
    scene.lights.add(Prism.Light{kind: .Point, intensity: 25})
    scene.nodes.add(Prism.Node{light: 0, translation: {0.85, 0, 0.8}})
    scene.roots.add(1)

    let front = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    scene.nodes[1].translation.z = -0.8
    let rear = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(64, 64)
    Console.printf("punctual light through rough glass: front %, rear %\n", front.r, rear.r)
    Swag.require(front.r < 3 and rear.r > 20, "direct transmission accepts light from the viewer's side of the glass")
}

// A closed volume can see the lighting environment through its exit surface. The two
// interfaces also give the distance over which the volume filters that light.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, 1, 0.6)
    renderer.settings.headlight = 0
    renderer.settings.samples   = 1
    renderer.settings.tracedReflections.frontLayer = false
    with ref renderer.settings.screenSpace
    {
        .enabled = true
        .occlusion.enabled   = false
        .reflections.enabled = false
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{metallic: 0, roughness: 0, transmission: 1,
                                       volume: {thickness: 0.8, attenuationDistance: 0.8, attenuationColor: {0.25, 1, 1}}})
    scene.materials.add(Prism.Material{unlit: true, baseColor: {0, 0, 0, 1}})
    var sphere = primitiveOf(0)
    addSphere(ref sphere, 0.4, 24)
    var primitives: Array!{Prism.Primitive}
    primitives.add(#move sphere)
    placeMesh(ref scene, #move primitives)
    scene.nodes[0].translation = {0.26, 0.19, 0}

    let raster = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(77, 54)
    renderer.settings.tracedReflections.enabled = true
    let sky = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(77, 54)
    Swag.require(livePasses(ref renderer, "glass refraction") == 1)

    // Separate the two hemispheres without changing any geometry or material of the volume.
    let whole = scene.meshes[0].primitives[0]
    var front = whole
    var rear  = whole
    front.indices.clear()
    rear.indices.clear()
    for i in whole.triangleCount()
    {
        let corners = whole.indices.toSlice()[i * 3 until i * 3 + 3]
        let side    = whole.positions[corners[0]].z + whole.positions[corners[1]].z + whole.positions[corners[2]].z
        if side >= 0
        {
            front.indices.add(corners)
        }
        else
        {
            rear.indices.add(corners)
        }
    }

    scene.meshes[0].primitives[0] = #move front
    scene.meshes[0].primitives.add(rear)
    let split = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(77, 54)
    Swag.require(Math.abs(cast(s32, split.g) - sky.g) <= 2 and Math.abs(cast(s32, split.r) - sky.r) <= 2,
                 Format.toString("the split shell changes the exit color from % to %", sky.g, split.g))

    scene.meshes[0].primitives.removeBack()
    var separate: Array!{Prism.Primitive}
    separate.add(rear)
    placeMesh(ref scene, #move separate)
    scene.nodes[1].translation = scene.nodes[0].translation
    let unrelated = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(77, 54)
    Swag.require(cast(s32, unrelated.g) + 40 < split.g, "an unrelated placement supplies the exit wall")
    scene.roots.removeBack()
    scene.nodes.removeBack()
    scene.meshes.removeBack()
    scene.meshes[0].primitives.add(#move rear)

    addSquare(ref scene, 1, -1.5, 1)
    let blocked = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(77, 54)

    Console.printf("glass exits: raster %, sky %/%, blocked %\n", raster.g, sky.r, sky.g, blocked.g)
    Swag.require(sky.g > raster.g + 80 and sky.g > sky.r + 40,
                 "the glass exit loses the sky radiance or its volume attenuation")
    Swag.require(blocked.g < sky.g / 2, "the glass exit sees the sky through an opaque wall")

    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 0, 0, 0.75}, alphaMode: .Blend})
    scene.meshes[1].primitives[0].material = 2
    let blended = (expect drawnFromFront(gpu, ref renderer, ref scene, 128, 128)).pixelColor(77, 54)
    Swag.require(blended.r > blended.g + 50 and blended.g < sky.g / 2,
                 "the glass exit replaces a blended layer with the sky")

    discard expect drawnFromFront(gpu, ref renderer, ref scene, 672, 672)
    Swag.require(livePasses(ref renderer, "glass refraction") == 0,
                 "the glass exit traces a volume beyond the pixel budget")
}

// An index-matched volume gets its attenuation from the layered transmission result.
#[Swag.TestTag("integration.renderer.vulkan.closedglass")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, 1, 0.6)
    renderer.settings.headlight                        = 0
    renderer.settings.samples                          = 1
    renderer.settings.tracedReflections.frontLayer     = false
    renderer.settings.screenSpace.enabled              = true
    renderer.settings.screenSpace.occlusion.enabled    = false
    renderer.settings.screenSpace.diffuse.enabled      = false
    renderer.settings.screenSpace.reflections.enabled  = false
    renderer.settings.screenSpace.antiAliasing.enabled = false

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{metallic: 0, roughness: 0, transmission: 1, ior: 1,
                                       volume: {thickness: 0.8, attenuationDistance: 0.8, attenuationColor: {0.25, 1, 1}}})
    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 1, 1, 1}})
    var sphere = primitiveOf(0)
    addSphere(ref sphere, 0.4, 24)
    var primitives: Array!{Prism.Primitive}
    primitives.add(#move sphere)
    placeMesh(ref scene, #move primitives)
    addSquare(ref scene, 1, -1.5, 1)

    let raster = (expect drawnFromFront(gpu, ref renderer, ref scene, 96, 96)).pixelColor(48, 48)
    renderer.settings.tracedReflections.enabled = true
    let matched = (expect drawnFromFront(gpu, ref renderer, ref scene, 96, 96)).pixelColor(48, 48)
    Swag.require(livePasses(ref renderer, "glass refraction") == 0)
    Swag.require(matched == raster and matched.g > matched.r + 20)

    scene.materials[0].ior = 1.5
    discard expect drawnFromFront(gpu, ref renderer, ref scene, 96, 96)
    Swag.require(livePasses(ref renderer, "glass refraction") == 1)
}

// Two small closed volumes share the ray budget while keeping their own screen coordinates.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not Prism.TracedReflections.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, 1, 0.6)
    renderer.settings.headlight                        = 0
    renderer.settings.samples                          = 1
    renderer.settings.resolution                       = {maxPixels: 0, maxScale: 1}
    renderer.settings.tracedReflections.enabled        = true
    renderer.settings.tracedReflections.frontLayer     = false
    renderer.settings.screenSpace.enabled              = true
    renderer.settings.screenSpace.occlusion.enabled    = false
    renderer.settings.screenSpace.diffuse.enabled      = false
    renderer.settings.screenSpace.reflections.enabled  = false
    renderer.settings.screenSpace.antiAliasing.enabled = false

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{metallic: 0, roughness: 0.015, transmission: 1,
                                       volume: {thickness: 0.64, attenuationDistance: 1, attenuationColor: {0.6, 0.9, 1}}})
    var sphere = primitiveOf(0)
    addSphere(ref sphere, 0.32, 24)
    var primitives: Array!{Prism.Primitive}
    primitives.add(#move sphere)
    placeMesh(ref scene, #move primitives)
    scene.nodes[0].translation = {-1.2, 0, 0}
    let left = expect drawnFromFront(gpu, ref renderer, ref scene, 640, 360)
    scene.nodes[0].translation = {1.2, 0, 0}
    let right = expect drawnFromFront(gpu, ref renderer, ref scene, 640, 360)
    scene.nodes.add(Prism.Node{mesh: 0, translation: {-1.2, 0, 0}})
    scene.roots.add(1)
    let pair = expect drawnFromFront(gpu, ref renderer, ref scene, 640, 360)
    Swag.require(livePasses(ref renderer, "glass refraction") == 1,
                 "a gap between glass volumes uses their shared ray budget")
    for y in 175 to 184
    {
        for x in 140 to 153
        {
            let singleLeft  = left.pixelColor(x, y)
            let singleRight = right.pixelColor(639 - x, y)
            Swag.require(singleLeft.g > 100 and singleRight.g > 100)
            Swag.require(pair.pixelColor(x, y) == singleLeft and pair.pixelColor(639 - x, y) == singleRight,
                         "each glass uses the exit color at its own screen coordinates")
        }
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// Builds a wall one unit behind the origin, unlit and white, or black with a white square in
// the middle of the view, and a small slab of the roughest glass, `slab`, near the top left
// corner of the view.
func averagingScene(slab: Prism.Material, patch: bool)->Prism.Scene
{
    var result: #returntype
    result.materials.add(Prism.Material{baseColor: patch ? Vector4{0, 0, 0, 1} : Vector4{1, 1, 1, 1}, unlit: true})
    result.materials.add(slab)
    result.materials.add(Prism.Material{unlit: true})
    addSquare(ref result, 4, -1, 0)
    addSquare(ref result, 0.25, 0, 1, 0, 1, {-1.6, 0.85, 0})
    if patch
    {
        addSquare(ref result, 0.4, -0.5, 2)
    }

    return result
}

// The roughest glass shows the mean of the whole view behind it, for views whose levels of
// detail are not halves of each other: 200 by 120 pixels halves to 25 by 15, then 12 by 7,
// 6 by 3, 3 by 1. Each level is the exact mean of what it covers in the level above, so the
// glass in front of a white square on black transmits the square's share of the view, as much
// of what it transmits in front of a white wall.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect refractionRenderer(gpu, 1, 0)

    let sizes: [2] Vector2 = [{200, 120}, {160, 90}]
    for size in sizes
    {
        let width  = cast(u32, size.x)
        let height = cast(u32, size.y)

        // Where the center of the slab lands, from the projection of `frontCamera`.
        let camera = frontCamera()
        let extent = camera.distance * Math.tan(camera.verticalFov.radians * 0.5)
        let x      = cast(s32, (1 - 1.6 / (extent * size.x / size.y)) * 0.5 * size.x)
        let row    = cast(s32, (1 - 0.85 / extent) * 0.5 * size.y)

        let glass   = Prism.Material{metallic: 0, roughness: 1, transmission: 1}
        var bare    = averagingScene(Prism.Material{transmission: 0, unlit: true, baseColor: {0, 0, 0, 1}}, true)
        var patched = averagingScene(glass, true)
        var white   = averagingScene(glass, false)

        // The share of the view the square covers, the slab drawn black over the wall.
        let view  = expect drawnFromFront(gpu, ref renderer, ref bare, width, height)
        var share = 0_f32
        for y in height
        {
            for column in width
            {
                share += view.pixelColor(cast(s32, column), cast(s32, y)).toLinear().x
            }
        }

        share /= cast(f32, width * height)
        let behindSquare = (expect drawnFromFront(gpu, ref renderer, ref patched, width, height)).pixelColor(x, row).toLinear().x
        let behindWall   = (expect drawnFromFront(gpu, ref renderer, ref white, width, height)).pixelColor(x, row).toLinear().x

        // At the last (1 by 1) level the rest of the footprint sees the black sky.
        // Allow for the dielectric reflection and the output quantization.
        let coverage = (0.5 + (cast(f32, x) + 0.5) / size.x) * (0.5 + (cast(f32, row) + 0.5) / size.y)
        Swag.require(share > 0.02 and Math.abs(behindWall - 0.96 * coverage) < 0.05)
        Swag.require(Math.abs(behindSquare / behindWall - share) <= 0.15 * share)
    }
}

// Two exact layers leave 64 HDR samples in the additive tail. At this
// depth the former half-float numerator overflowed before normalization.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not AlphaResources.supports(gpu.features(), 32, 32)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect refractionRenderer(gpu, exposure: 1, sky: 0)
    renderer.settings.samples = 1
    var scene: Scene
    scene.materials.add(Material{unlit: true, alphaMode: .Blend, baseColor: {59904, 0, 0, 0.9}})
    for layer in 66
    {
        addSquare(ref scene, 0.15, 2.78 - cast(f32, layer) * 0.00005, 0)
    }

    for order in 2
    {
        if order
        {
            for i in 33
            {
                swap(ref scene.roots[i], ref scene.roots[65 - i])
            }
        }

        discard expect drawnFromFront(gpu, ref renderer, ref scene, 32, 32)
        let weights = accessOf(ref renderer, "alpha resolve", "alpha tail weights", .Sampled)
        Swag.require(weights != null)
        let raw    = expect Prism.readTexture(gpu, {weights.texture})
        let sample = texelAt(raw, 16, 16)
        Swag.require(sample.w > 0 and Math.abs(sample.x / sample.w - 59904) < 600)
    }
}
