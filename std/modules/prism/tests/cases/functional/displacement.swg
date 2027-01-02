#global private

using Core, Core.Math

// A joined quad gains only one vertex on its shared diagonal. Every backend samples the same
// normalized height grid and produces geometry with the same normals and tangent frame.
#test
{
    var source: Primitive
    source.positions.add([Vector3{0, 0, 0}, {1, 0, 0}, {0, 0, 1}, {1, 0, 1}])
    source.indices.add([0_u32, 2, 1, 1, 2, 3])
    source.texCoordSets.resize(1)
    source.texCoordSets[0].add([Vector2{0, 0}, {1, 0}, {0, 1}, {1, 1}])
    source.colors.add([Vector4{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 1, 1}])
    let heights: [6] f32 = [0, 0.25, 0.5, 0.5, 0.75, 1]
    let options = DisplacementOptions{meters: 1.0, midlevel: 0.25, subdivisions: 1}
    let native  = expect source.displaced(heights, 3, 2, options)
    Swag.require(source.positions.count == 4 and source.positions[3].y == 0)
    Swag.require(native.positions.count == 9 and native.indices.count == 24)
    Swag.require(native.normals.count == 9 and native.tangents.count == 9 and native.colors.count == 9)
    Swag.require(native.positions[3].y == 0.75 and native.positions[0].y == -0.25)
    Swag.require(native.positions[5] == Vector3{0.5, 0.25, 0.5})
    Swag.require(native.normals[0].y > 0.7 and native.normals[0].x < 0 and native.normals[0].z < 0)
    requireError(try source.displaced(heights, 2, 2, options))
    requireError(try source.displaced(heights, 3, 2, {texCoord: 3}))

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    let actual       = expect source.displaced(heights, 3, 2, options, gpu)
    Swag.require(device.stats().dispatches == 1)
    Swag.require(actual.indices.toSlice() == native.indices.toSlice())
    for p, index in actual.positions
    {
        Swag.require((p - native.positions[index]).length() < 1e-6)
        Swag.require((actual.normals[index] - native.normals[index]).length() < 1e-6)
    }
}

func parallaxPlate(depth: f32, rebaseUv: bool)->Scene
{
    var scene = texturedSquares(1, {})

    // Constant-height terraces have abrupt steps at a different phase from the color chart.
    // At an oblique angle the relief must move the color chart without changing coverage.
    const Size = 32
    var colors, heights: Array!{u8}
    for row in Size
    {
        for column in Size
        {
            let light          = ((row / 4) + (column / 4)) % 2 == 0
            let h              = column % 8 < 4 ? 225_u8 : 35_u8
            let rgb:    [4] u8 = light ? [231, 211, 165, 255] : [37, 76, 109, 255]
            let packed: [4] u8 = [h, 255, 0, 255]
            colors.add(rgb)
            heights.add(packed)
        }
    }

    scene.images.add(Pixel.Image.create(Size, Size, .RGBA8, colors.toSlice()))
    scene.images.add(Pixel.Image.create(Size, Size, .RGBA8, heights.toSlice()))
    scene.textures.add(Texture{image: 1, sampler: 0})
    scene.materials[0].unlit           = false
    scene.materials[0].metallic        = 0
    scene.materials[0].parallaxDepthUv = depth
    scene.materials[0].setTexture(.MetallicRoughness, {texture: 1})
    let primitive = ref scene.meshes[0].primitives[0]
    primitive.generateTangents()
    if rebaseUv
    {
        primitive.texCoordSets.resize(3)
        for uv in primitive.texCoordSets[0]
        {
            primitive.texCoordSets[1].add({2 * uv.x + 0.25, 0.5 * uv.y + 0.125})
            primitive.texCoordSets[2].add({0.75 - 0.5 * uv.x, 2 * uv.y + 0.25})
        }

        // The inverse transformations give the same texture coordinates as UV0.
        scene.materials[0].setTexture(.MetallicRoughness, {texture: 1, texCoord: 1, transform: {scale: {0.5, 2}, offset: {-0.125, -0.25}}})
        scene.materials[0].setTexture(.BaseColor, {texture: 0, texCoord: 2, transform: {scale: {-2, 0.5}, offset: {1.5, -0.125}}})
    }

    return scene
}

func renderParallax(gpu: IDevice, depth: f32, yaw: f32, visibility: bool, rebaseUv = false)->Pixel.Image
{
    var scene = parallaxPlate(depth, rebaseUv)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16, quality: .Reference})
    renderer.settings = cpuRenderSettings()
    renderer.settings.mode             = .Neutral
    renderer.settings.visibilityBuffer = visibility
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)
    let target = expect gpu.createTarget({width: 80, height: 64})
    defer gpu.destroyTarget(target)
    var camera = OrbitCamera{distance: 3.2, yaw: Angle.fromDegrees(yaw), sceneRadius: 2}
    expect renderer.render(ref world, camera, target, {})
    discard requireVisibilityPath(ref renderer, false, visibility)
    return expect Prism.readTarget(gpu, target)
}

// The surface shader marches the same material at a grazing angle and keeps the normal-incidence
// image unchanged. Also exercise the visibility resolve, where gradients come from the triangle.
#test
{
    const Depth = 0.12_f32
    for visibility in [false, true]
    {
        let device = expect openCpuGoldenDevice()
        defer closeCpuTestDevice(device)
        let gpu: IDevice = device
        let flat         = renderParallax(gpu, 0, 56, visibility)
        let relief       = renderParallax(gpu, Depth, 56, visibility)
        let headOn       = renderParallax(gpu, Depth, 0, visibility)
        let flatHeadOn   = renderParallax(gpu, 0, 0, visibility)
        Swag.require(countDifferent(flat, relief, 10) > 250)

        // The perspective eye is head-on only at the center; small offsets elsewhere are valid.
        let a = headOn.pixelColor(40, 32)
        let b = flatHeadOn.pixelColor(40, 32)
        Swag.require(Math.abs(cast(s32, a.r) - b.r) <= 6)
    }
}

// Equivalent affine charts give the same relief when the height and color maps use different sets.
#test
{
    const Depth = 0.12_f32
    for visibility in [false, true]
    {
        let device = expect openCpuGoldenDevice()
        defer closeCpuTestDevice(device)
        let gpu: IDevice = device
        let reference = renderParallax(gpu, Depth, 56, visibility)
        let remapped = renderParallax(gpu, Depth, 56, visibility, rebaseUv: true)
        let changed = countDifferent(reference, remapped, 4)
        Swag.require(changed <= 8, Format.toString("% relief pixels differ with visibility %", changed, visibility))
    }
}

// A displaced chart can jump between heights within the quad. Both shading paths use the
// footprint of the original chart when selecting texture mips.
#test
{
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    let forward = renderParallax(gpu, 0.16, 64, false, rebaseUv: true)
    let visible = renderParallax(gpu, 0.16, 64, true, rebaseUv: true)
    let changed = countDifferent(forward, visible, 6)
    Swag.require(changed <= 8, Format.toString("% pixels select different parallax mips in forward and visibility shading", changed))
}
