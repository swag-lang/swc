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

    for language in [ShaderLanguage.Glsl, .Swag]
    {
        let device = expect openCpuTestDevice(language: language)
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
}

func parallaxPlate(depth: f32)->Scene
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
    scene.meshes[0].primitives[0].generateTangents()
    return scene
}

func renderParallax(gpu: IDevice, depth: f32, yaw: f32, visibility: bool)->Pixel.Image
{
    var scene = parallaxPlate(depth)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16, quality: .Reference})
    renderer.settings = cpuRenderSettings()
    renderer.settings.neutralLighting  = true
    renderer.settings.visibilityBuffer = visibility
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 80, height: 64})
    defer gpu.destroyTarget(target)
    var camera = OrbitCamera{distance: 3.2, yaw: Angle.fromDegrees(yaw), sceneRadius: 2}
    expect renderer.render(ref world, camera, target, {})
    discard requireVisibilityPath(ref renderer, false, visibility)
    return expect gpu.readTarget(target)
}

// Both surface shaders march the same material at a grazing angle and keep the normal-incidence
// image unchanged. Also exercise the visibility resolve, where gradients come from the triangle.
#test
{
    const Depth = 0.12_f32
    for visibility in [false, true]
    {
        var outputs: Array!{Pixel.Image}
        for language in [ShaderLanguage.Glsl, .Swag]
        {
            let device = expect openCpuGoldenDevice(language: language)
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
            outputs.add(relief)
        }

        Swag.require(countDifferent(outputs[0], outputs[1], 8) <= 30)
    }
}
