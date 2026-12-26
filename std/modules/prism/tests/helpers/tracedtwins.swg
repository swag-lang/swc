#global internal

using Core, Core.Math

// A scene that a renderer has prepared for the traced passes, on a CPU device that compiles the shaders of both languages.
//
// A pass then runs in each language with the same buffers, on the surfaces of a [[ScreenScene]], whose floor and balls are in the
// scene. Other objects cross the rays: a map of coverage, a blend, thin and closed glass, faces that cast no shadow, a mirrored
// placement and lights.
#[Swag.NoCopy]
struct TracedTwins
{
    device:   *CpuDevice
    renderer: Renderer
    world:    RenderWorld
    target:   TargetHandle
    trace:    Shading.TraceScene
    strays:   u32      // Channels that can differ: a ray that grazes an edge goes either way.
    isMean:   bool     // Compare the means of the channels instead. A blend draws its coverage from the bits of the ray, so its last digit changes everything.
}

// The blended surfaces of the scene of [[TracedTwins]].
enum TwinLayers
{
    None
    Films      // Two unlit ones, which a glass shows in order, with a rough glass and lamps.
    Deep       // A third one too, whose coverage is a sample.
    Lit        // Others, whose coverage is a sample.
    Stacks     // Two lit ones over a part of the floor, a third one over a corner of them, and a metal under a lamp.
    Panels     // One before a half of the camera, under large panels that emit light.
    Signs      // None, and only the image sees the light of the emitters. A sheet is partly a polished metal.
    Terrain    // None, and layers of a terrain paint the floor and the balls along the axes, and a slope along its coordinates.
}

impl TracedTwins
{
    // Materials of the scene.
    private const Plain       = 0_u32
    private const Masked      = 1_u32
    private const Blended     = 2_u32
    private const ThinGlass   = 3_u32
    private const Shell       = 4_u32
    private const Shadowless  = 5_u32
    private const FrontShadow = 6_u32
    private const Emissive    = 7_u32
    private const Film        = 8_u32
    private const RoughGlass  = 9_u32
    private const Curtain     = 10_u32
    private const Metal       = 11_u32
    private const Rocks       = 12_u32
    private const Slope       = 13_u32

    // Opens a device for [[create]], with ray queries or not.
    func open(rayQuery: bool)->*CpuDevice
    {
        return expect CpuDevice.open({cacheDirectory: testShaderDirectory(), checkShaders: true, rayQuery: rayQuery, shaderLanguage: .Swag})
    }

    // Prepares the scene. The rays go through acceleration structures when the device has ray queries.
    func create(device: *CpuDevice, layers: TwinLayers = .None)->TracedTwins
    {
        let gpu: IDevice = device
        var result       = TracedTwins{device: device, renderer: expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16}), strays: 8, isMean: layers == .Lit}
        let settings     = ref result.renderer.settings
        deref settings = cpuRenderSettings()
        settings.screenSpace.enabled             = true
        settings.screenSpace.occlusion.traced    = true
        settings.screenSpace.reflections.enabled = false
        settings.screenSpace.diffuse.enabled     = false
        settings.tracedReflections.enabled       = true
        settings.shadows.traced.enabled          = true
        settings.emissiveLights                  = true

        var scene = tracedScene(layers)
        expect result.renderer.upload(ref scene)
        result.world.extract(ref scene)
        let sun = Matrix4x4.createLookAt({0, 0, 0}, {-0.6, -1, -0.4}, {0, 1, 0}).inverted()
        discard result.world.addLight(Light{kind: .Directional, intensity: 3}, sun)
        if layers == .Films or layers == .Deep
        {
            for i in 6
            {
                let place = Matrix4x4.createTranslation({i * 0.9 - 2, 1.6, 1.5 - i * 0.5})
                discard result.world.addLight(Light{kind: i % 3 == 0 ? .Spot : .Point, intensity: 2 + i, range: i % 2 == 0 ? 0.0 : 4.0, innerConeAngle: 0.5, outerConeAngle: 1.2}, place)
            }
        }

        result.target = expect gpu.createTarget({width: 32, height: 24})
        var camera: OrbitCamera
        camera.fit(scene.bounds())
        camera.orbit(Angle.fromDegrees(25), Angle.fromDegrees(35))
        camera.distance *= 0.55

        // The second frame has the structures that the first one builds.
        for 2
        {
            expect result.renderer.render(ref result.world, camera, result.target, {0, 0, 0, 1})
        }

        let tables = result.renderer.rayScene.constants()
        Swag.require(result.renderer.rayScene.frame.hasTop() == gpu.features().rayQuery)
        result.trace = {
            [tables.sceneTables[0], tables.sceneTables[1], tables.sceneTables[2], tables.sceneTables[3]],
            [tables.worldTables[0], tables.worldTables[1], tables.worldTables[2], tables.worldTables[3]],
            [tables.lightTables[0], tables.lightTables[1], tables.lightTables[2], tables.lightTables[3]]}
        return result
    }

    // Returns the descriptor of a buffer that holds `values`.
    mtd buffer!{T}(values: [..] const T)->u32
    {
        let gpu: IDevice = .device
        let bytes        = Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))
        let buffer       = expect gpu.createBuffer(BufferDesc{size: bytes.count, usage: .Storage, memory: .Upload}, bytes)
        return (expect gpu.createBufferDescriptor(buffer, 0, 0)).index
    }

    // Returns the descriptor of a texture without other levels.
    mtd texture!{T}(width, height: u32, format: TextureFormat, values: [..] const T)->u32
    {
        let gpu: IDevice = .device
        let bytes        = Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))
        let texture      = expect gpu.createTexture({width: width, height: height, format: format, mipmaps: false}, bytes)
        return (expect gpu.createTextureDescriptor(texture)).index
    }

    // Runs a pass in both languages, and compares the image of half floats that it writes, to which `place` gives a descriptor.
    //
    // Returns what the GLSL writes.
    mtd compare!{T}(shaders: ShaderSources, push: T, place: func||(*T, u32), width, height: u32, tolerance: f32)->Array!{f32}
    {
        let gpu: IDevice = .device
        Swag.require(isSwagStage(shaders.swagCompute), "the shader is not in the two languages")
        var results: [2] Array!{f32}
        for isSwag in 2_u32
        {
            var sources = shaders
            if isSwag == 0
            {
                sources.swagCompute = ""
            }

            let image     = expect gpu.createTexture({width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true}, [])
            var constants = push
            place(ref constants, (expect gpu.createStorageTextureDescriptor(image, 0)).index)
            var list: CommandList
            list.setPipeline(expect gpu.createComputePipeline({shaders: sources, pushConstantBytes: cast(u32, #sizeof(T))}))
            list.setPushConstants(constants)
            list.dispatch((width + 7) / 8, (height + 7) / 8, 1)
            discard expect submitList(gpu, ref list)

            var bytes: Array!{u8}
            expect gpu.readTextureBytes({texture: image}, ref bytes)
            for half in Swag.makeSlice(cast([*] const u16, bytes.toSlice().buffer), bytes.count / 2)
            {
                results[isSwag].add(halfToFloat(half))
            }
        }

        if .isMean
        {
            var sums: [2] [4] f32
            for language in 2
            {
                for value, i in results[language]
                {
                    sums[language][i % 4] += value / cast(f32, results[language].count / 4)
                }
            }

            for i in 4
            {
                Swag.require(Math.abs(sums[0][i] - sums[1][i]) <= 0.01, Format.toString("the mean of the channel % is % in GLSL, % in Swag", i, sums[0][i], sums[1][i]))
            }

            return results[0]
        }

        var wrong: u64
        var first: u64
        for i in results[0].count where not (Math.abs(results[0][i] - results[1][i]) <= tolerance * Math.max(1, Math.abs(results[0][i])))
        {
            first = wrong == 0 ? i : first
            wrong += 1
        }

        Swag.require(wrong <= .strays, Format.toString("% channels of % differ, the first one is %: % in GLSL, % in Swag", wrong, results[0].count, first, results[0][first], results[1][first]))
        return results[0]
    }

    private func tracedScene(layers: TwinLayers)->Scene
    {
        var result: #returntype

        // An image whose alpha and colors change across it.
        var texels: [16 * 16] [4] u8
        for y in 16
        {
            for x in 16
            {
                let alpha = (x / 4 + y / 4) % 2 == 0 ? 255_u64 : x * 7
                texels[y * 16 + x] = [cast(u8, 255 - x * 9), cast(u8, 100 + y * 10), 200, cast(u8, alpha)]
            }
        }

        result.images.add(Pixel.Image.create(16, 16, .RGBA8, Swag.makeSlice(cast(*const u8, ref texels), #sizeof(texels))))
        result.samplers.add(Sampler{wrapS: .MirroredRepeat})
        result.textures.add(Texture{image: 0, sampler: 0})

        result.materials.add(Material{baseColor: {0.8, 0.7, 0.6, 1}, metallic: 0, roughness: 0.6})
        var masked = Material{baseColor: {0.9, 0.9, 0.9, 1}, metallic: 0, alphaMode: .Mask, alphaCutoff: 0.4, doubleSided: true}
        masked.setTexture(.BaseColor, {texture: 0, transform: {offset: {0.1, 0.2}, scale: {2.5, 1.5}}})
        masked.setTexture(.Normal, {texture: 0})
        result.materials.add(masked)
        result.materials.add(Material{baseColor: {0.4, 0.6, 0.9, 0.5}, metallic: 0, alphaMode: .Blend, doubleSided: true})
        var glass = Material{baseColor: {0.5, 0.9, 0.7, 1}, metallic: 0, roughness: 0, transmission: 1, ior: 1.4}
        glass.setTexture(.BaseColor, {texture: 0})
        result.materials.add(glass)
        result.materials.add(Material{baseColor: {0.95, 0.9, 0.8, 1}, metallic: 0, roughness: 0, transmission: 1, volume: {thickness: 0.1, attenuationDistance: 0.4, attenuationColor: {0.4, 0.8, 0.9}}})
        result.materials.add(Material{baseColor: {0.8, 0.2, 0.2, 1}, metallic: 0, shadowless: true})
        result.materials.add(Material{baseColor: {0.2, 0.8, 0.2, 1}, metallic: 0, frontFaceShadow: true})
        var light = Material{baseColor: {0, 0, 0, 1}, metallic: 0, emissive: {1, 0.8, 0.5}, emissiveStrength: 4}
        light.setTexture(.Emissive, {texture: 0})
        light.visibleEmissionOnly = layers == .Signs
        result.materials.add(light)

        result.materials.add(Material{baseColor: {0.9, 0.3, 0.6, 0.4}, metallic: 0, alphaMode: .Blend, unlit: true, doubleSided: true})
        glass.roughness = 0.2
        result.materials.add(glass)
        var curtain = Material{baseColor: {0.8, 0.8, 0.7, 1}, metallic: 0, doubleSided: true, diffuseTransmission: {factor: 0.6, color: {0.9, 0.7, 0.5}}}
        curtain.setTexture(.DiffuseTransmissionColor, {texture: 0})
        if layers == .Signs
        {
            curtain.metallic  = 0.5
            curtain.roughness = 0.05
        }

        result.materials.add(curtain)

        result.materials.add(Material{baseColor: {0.9, 0.8, 0.6, 0.7}, metallic: 1, roughness: 0.4, alphaMode: .Blend, doubleSided: true})

        if layers == .Terrain
        {
            result.materials.add(Material{baseColor: {0.9, 0.8, 0.7, 1}, metallic: 0, terrain: {layers: [14, 15, 16, 14], heightBlend: 2, triplanarPeriod: 3}})
            result.materials.add(Material{baseColor: {0.7, 0.8, 0.9, 1}, metallic: 0, terrain: {layers: [15, 14, 16, NoMaterial], heightBlend: 1}})
            var rock = Material{baseColor: {0.9, 0.6, 0.5, 1}, metallic: 0.2, roughness: 0.9}
            rock.setTexture(.BaseColor, {texture: 0})
            rock.setTexture(.Normal, {texture: 0})
            result.materials.add(rock)
            var moss = Material{baseColor: {0.4, 0.8, 0.5, 1}, metallic: 0.5, roughness: 0.6}
            moss.setTexture(.MetallicRoughness, {texture: 0, transform: {offset: {0.3, 0.1}, scale: {1.5, 2}}})
            result.materials.add(moss)
            result.materials.add(Material{baseColor: {0.6, 0.6, 0.7, 1}, metallic: 0})
            placeQuad(ref result, Slope, {-5, 0, -1.5}, {10, 0, 0}, {0, 3, -2})
        }

        // The floor and the balls of the screen.
        let ground = layers == .Terrain ? Rocks : Plain
        placeQuad(ref result, ground, {-6, 0, 6}, {12, 0, 0}, {0, 0, -12})
        const Balls: [3] Vector4 = [{0, 0.7, 0, 0.7}, {1.3, 0.3, 0.8, 0.3}, {-1.5, 0.9, -1, 0.9}]
        for ball in Balls
        {
            var primitive = primitiveOf(ground)
            addSphere(ref primitive, ball.w, 12)
            placeAt(ref result, #move primitive, {ball.x, ball.y, ball.z})
        }

        placeQuad(ref result, Masked, {-2, 0.05, 1.6}, {1.5, 0, 0}, {0, 1.4, -0.3})
        if layers == .Lit
        {
            placeQuad(ref result, Blended, {0.4, 0.1, 1.5}, {1.2, 0, 0.3}, {0, 0.9, 0})
            placeQuad(ref result, Blended, {-1.4, 2.2, 1}, {2.4, 0, 0.3}, {0, 0.2, -1.2})
        }

        if layers == .Stacks
        {
            placeQuad(ref result, Blended, {-3, 0.15, 3}, {3.5, 0, 0}, {0, 0.1, -3})
            placeQuad(ref result, Blended, {-2, 0.4, 3.5}, {3.5, 0, 0}, {0, 0.1, -3})
            placeQuad(ref result, Blended, {-1.5, 0.6, 3.2}, {1, 0, 0}, {0, 0.1, -1})
            placeQuad(ref result, Metal, {0.6, 0.2, 4.2}, {2.6, 0, 0}, {0, 0.1, -2.6})
            placeQuad(ref result, Emissive, {1, 0.7, 2.4}, {1.6, 0, 0}, {0, 0.7, 0.1})
        }

        if layers == .Panels or layers == .Signs
        {
            placeQuad(ref result, Emissive, {-3, 3, -1.5}, {2.5, 0, 0}, {0, 0, 2.5})
            placeQuad(ref result, Emissive, {0.5, 2.6, 1.5}, {2, 0, 0}, {0, 0.6, 2})
        }

        if layers == .Panels
        {
            placeQuad(ref result, Blended, {2.3, 1.63, 3.68}, {0.3, 0, -0.18}, {0, 0.5, 0})
        }

        if layers == .Films or layers == .Deep
        {
            for i in layers == .Deep ? 3 : 2
            {
                placeQuad(ref result, Film, {-3, 1.6 + i * 0.4, 3}, {5, 0, 0}, {0, 0.1, -5})
            }

            placeQuad(ref result, RoughGlass, {-3.5, 0.02, 4.5}, {3.4, 0, 0}, {0, 0, -4})
            placeQuad(ref result, ThinGlass, {0.4, 0.03, 4.5}, {3, 0, 0}, {0, 0, -4})
        }

        placeQuad(ref result, ThinGlass, {1.9, 0, 1.4}, {0, 0, -1.6}, {0, 1.3, 0})
        placeQuad(ref result, ThinGlass, {2.2, 0, 1.4}, {0, 0, -1.6}, {0.1, 1.3, 0})
        placeQuad(ref result, Shadowless, {-0.6, 1.8, 0.9}, {1.1, 0, 0}, {0, 0, -1})
        placeQuad(ref result, FrontShadow, {-3, 1.5, 1}, {1, 0, 0}, {0, 0, -1})
        placeQuad(ref result, FrontShadow, {-3, 1.5, 0}, {0, 0, -1}, {1, 0, 0})
        placeQuad(ref result, Curtain, {-1.2, 0.6, 1.4}, {1.8, 0, 0.2}, {0, 1.1, 0.1})
        placeQuad(ref result, Curtain, {1.5, 1.2, -1.2}, {0, 0, 1.5}, {0.1, 1, 0})
        placeQuad(ref result, Emissive, {1.8, 1.8, -1}, {0, 0, 1.2}, {0.7, 0.3, 0})
        var shell = primitiveOf(Shell)
        addSphere(ref shell, 0.35, 8)
        placeAt(ref result, #move shell, {0.9, 0.36, 1.9})

        // Behind this one there is only the sky.
        var ball = primitiveOf(Shell)
        addSphere(ref ball, 0.9, 12)
        placeAt(ref result, #move ball, {-7, 0.8, -3})

        // The same strip, mirrored and stretched.
        var strip = primitiveOf(Masked)
        addQuad(ref strip, {0, 0, 0}, {1, 0, 0}, {0, 1, 0})
        addCoordinates(ref strip)
        placeAt(ref result, #move strip, {-0.4, 0, -1.4})
        result.nodes[result.nodes.count - 1].scale = {-1.6, 1.8, 1}
        return result
    }

    private func placeQuad(scene: *Scene, material: u32, origin, u, v: Vector3)
    {
        var primitive = primitiveOf(material)
        addQuad(ref primitive, origin, u, v)
        addCoordinates(ref primitive)
        if material == Slope
        {
            Swag.require(primitive.generateTangents())
        }

        placeAt(scene, #move primitive, {})
    }

    private func addCoordinates(primitive: *Primitive)
    {
        let corners:     [4] Vector2 = [{0, 1}, {1, 1}, {1, 0}, {0, 0}]
        var coordinates: Array!{Vector2}
        coordinates.add(corners)
        primitive.texCoordSets.add(#move coordinates)
    }

    private func placeAt(scene: *Scene, primitive: #move Primitive, position: Vector3)
    {
        var primitives: Array!{Primitive}
        primitives.add(#move primitive)
        placeMesh(scene, #move primitives)
        scene.nodes[scene.nodes.count - 1].translation = position
    }
}
