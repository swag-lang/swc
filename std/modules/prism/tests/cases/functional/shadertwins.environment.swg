#global private

using Core, Core.Math

// Returns a sky with a gradient and a small sun much brighter than it.
func sunnyPanorama()->Pixel.Image
{
    const Width  = 64
    const Height = 32
    var result = Pixel.Image.create(Width, Height, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for y in Height
    {
        for x in Width
        {
            let isSun = x > 40 and x < 44 and y > 20 and y < 24
            let first = (y * Width + x) * 3
            texels[first]     = isSun ? 90.0_f32 : cast(f32, x) / Width
            texels[first + 1] = isSun ? 80.0_f32 : cast(f32, y) / Height
            texels[first + 2] = isSun ? 60.0_f32 : 0.3
        }
    }

    return result
}

// Keeps every level of every face of a cube.
func keepCube(gpu: IDevice, twins: *ShaderTwins, cube: CubeMap, isSwag: bool)
{
    for level in cube.levels
    {
        for face in 6_u32
        {
            var bytes: Array!{u8}
            expect gpu.readTextureBytes({cube.texture, level: level, face: face}, ref bytes)
            twins.keepTexels(#move bytes, .Rgba32Float, isSwag)
        }
    }
}

// The maps of an environment are the same in the two languages: the cubes, the diffuse light, projected by a draw or in compute, and the
// table of the lobes.
#test
{
    var twins: ShaderTwins
    twins.tolerance = 2e-3
    for language in [ShaderLanguage.Glsl, .Swag]
    {
        let device = expect openCpuTestDevice(language: language)
        defer closeCpuTestDevice(device)
        let gpu: IDevice = device
        let isSwag       = language == .Swag
        var baker        = expect EnvironmentBaker.create(gpu, {brdfTableSize: 16, brdfTableSamples: 64})
        let environment  = expect baker.bake(sunnyPanorama(), {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 32, irradianceSize: 8, sheenSize: 8, sheenSamples: 32, format: .Rgba32Float})
        keepCube(gpu, ref twins, environment.radiance, isSwag)
        keepCube(gpu, ref twins, environment.specular, isSwag)
        keepCube(gpu, ref twins, environment.sheen, isSwag)

        var diffuse, table, projected: Array!{u8}
        expect gpu.readTextureBytes({environment.irradiance}, ref diffuse)
        expect gpu.readTextureBytes({baker.brdfTable}, ref table)

        // The device draws the projection, which keeps the order of its sums; the compute one has to agree with it.
        let source  = EnvironmentBaker.projectionSource()
        let image   = expect gpu.createTexture({width: 9, height: 1, format: .Rgba32Float, mipmaps: false, storage: true}, [])
        let sampler = expect gpu.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge})
        var list: CommandList
        list.setPipeline(expect gpu.createComputePipeline(EnvironmentBaker.projectionDesc(source)))
        list.setPushConstants(Shading.FilterPush{sourceSize: 8, output: (expect gpu.createStorageTextureDescriptor(image, 0)).index, level: 1, size: 9,
                                                 source: environment.radiance.entry.index, sampler: (expect gpu.createSamplerDescriptor(sampler)).index})
        list.dispatch(1)
        discard expect submitList(gpu, ref list)
        expect gpu.readTextureBytes({image}, ref projected)
        let drawn    = cast([*] const f32, diffuse.toSlice().buffer)
        let computed = cast([*] const f32, projected.toSlice().buffer)
        for i in 36
        {
            Swag.require(Math.abs(drawn[i] - computed[i]) <= 1e-3, Format.toString("coefficient %: % drawn, % computed", i, drawn[i], computed[i]))
        }

        twins.keepTexels(#move diffuse, .Rgba32Float, isSwag)
        twins.keepTexels(#move projected, .Rgba32Float, isSwag)
        twins.keepTexels(#move table, .Rgba16Float, isSwag)
    }

    Swag.require(twins.glsl.count == 6 * (5 + 3 + 2) + 3)
    twins.compareRuns()
}

// Returns the environment behind a cube, in perspective then without, then the same with marks.
func drawBackground(language: ShaderLanguage)->[4] Pixel.Image
{
    const Size = 96_u32
    var rig = expect GoldenRig.open(checked: true, language: language)
    defer rig.close()
    rig.renderer.settings.background = .Environment
    rig.renderer.settings.environmentIntensity = 1
    var result: #returntype
    for hasMarks in 2_u64
    {
        var scene = expect Scene.load(testFixturePath("cube.glb"))
        if hasMarks == 1
        {
            addMarks(ref scene)
        }

        expect rig.renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        for isOrthographic in 2_u64
        {
            var camera = orbit(ref scene, 35, 25, 1.7)
            camera.halfHeight = isOrthographic == 1 ? 2.5 : 0
            result[hasMarks * 2 + isOrthographic] = expect rig.frame(ref world, camera, Size, Size)
        }
    }

    return result
}

// Adds lines of a size in pixels and in the scene, opaque, blended and masked, and colored points.
func addMarks(scene: *Scene)
{
    let first = cast(u32, scene.materials.count)
    scene.materials.add(Material{baseColor: {1, 0.45, 0.05, 1}})
    scene.materials.add(Material{baseColor: {0.3, 1, 0.4, 0.5}, alphaMode: .Blend})
    scene.materials.add(Material{baseColor: {0.1, 0, 0, 0.7}, emissive: {0.6, 0.1, 0.1}, alphaMode: .Mask, alphaCutoff: 0.4})
    for material in 3_u32
    {
        let x     = cast(f32, material) * 0.4 - 0.4
        var lines = MarkSet{kind: .Lines, material: first + material, size: material == 1 ? 6.0_f32 : material == 0 ? 0.5 : 0.1, unit: material == 2 ? .Scene : .Pixels}
        lines.positions.add([Vector3{x, -1.6, 1.4}, Vector3{x, 1.6, 1.4}, Vector3{x + 1.2, 1.5, -1.4}])
        lines.indices.add([0_u32, 1, 1, 2])
        scene.meshes[0].marks.add(#move lines)
        var points = MarkSet{kind: .Points, material: first + material, size: material == 0 ? 1.0_f32 : 5}
        for index in 40
        {
            let turn = cast(f32, index) / 40
            points.positions.add({Math.cos(turn * 12) * 1.7, turn * 3 - 1.5 + x, Math.sin(turn * 12) * 1.7})
            points.colors.add({turn, 1 - turn, 0.5, 1})
        }

        scene.meshes[0].marks.add(#move points)
    }
}

// The environment behind a scene, and its lines and points, are the same in the two languages, up to one level.
#test
{
    let glsl = drawBackground(.Glsl)
    let swag = drawBackground(.Swag)
    Swag.require(glsl[0].pixelColor(1, 1).argb != glsl[0].pixelColor(1, 90).argb, "the environment shows")
    for i in 4
    {
        let distance = largestDifference(glsl[i], swag[i])
        Swag.require(distance <= 1, Format.toString("image %: the farthest channels differ by %", i, distance))
    }

    requireDifferent(glsl[0], glsl[2], 200, "the marks draw")
    requireDifferent(glsl[1], glsl[3], 200, "the marks draw")
}
