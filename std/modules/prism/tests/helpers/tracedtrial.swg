#global internal

using Core, Core.Math

// A scene that a renderer has prepared for the traced passes, on a CPU device that checks the shaders.
//
// A pass then runs with the same buffers, on the surfaces of a [[ScreenScene]], whose floor and balls are in the scene. Other
// objects cross the rays: a map of coverage, a blend, thin and closed glass, faces that cast no shadow, a mirrored placement and
// lights.
#[Swag.NoCopy]
struct TracedTrial
{
    device:   *CpuDevice
    renderer: Renderer
    world:    RenderWorld
    target:   TargetHandle
    trace:    Shading.TraceScene
}

// The blended surfaces of the scene of [[TracedTrial]].
enum TracedLayers
{
    None
    Films      // Two unlit ones, which a glass shows in order, with a rough glass and lamps.
    Deep       // A third one too, whose coverage is a sample.
    Lit        // Others, whose coverage is a sample.
    Stacks     // Two lit ones over a part of the floor, a third one over a corner of them, and a metal under a lamp.
    Panels     // One before a half of the camera, under large panels that emit light.
    Signs      // None, and only the image sees the light of the emitters. A sheet is partly a polished metal.
    Cutouts    // None, and no glass.
    Opaque     // None, and every surface stops the rays.
    Terrain    // None, and layers of a terrain paint the floor and the balls along the axes, and a slope along its coordinates.
}

impl TracedTrial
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
        return openStageDevice(rayQuery)
    }

    // Prepares the scene. The rays go through acceleration structures when the device has ray queries.
    func create(device: *CpuDevice, layers: TracedLayers = .None, materialFactors = false, studio = false, unlit = false, emitters = false, sheets = false)->TracedTrial
    {
        let gpu: IDevice = device
        var result       = TracedTrial{device: device, renderer: expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16})}
        let settings     = ref result.renderer.settings
        deref settings = cpuRenderSettings()
        settings.screenSpace.enabled             = true
        settings.screenSpace.occlusion.traced    = true
        settings.screenSpace.reflections.enabled = false
        settings.screenSpace.diffuse.enabled     = false
        settings.tracedReflections.enabled       = true
        settings.shadows.traced.enabled          = true
        settings.emissiveLights                  = true
        if materialFactors
        {
            settings.environmentIntensity = studio ? 1 : 0
        }

        // A renderer without an environment bakes its studio at its first frame, which the CPU device interprets for most
        // of a trial's setup. The trials compare shaders with one another and need no particular sky.
        expect result.renderer.useEnvironment(constantImage({0.25, 0.5, 0.75}), {cubeSize: 8, specularSize: 8, specularLowestSize: 8,
                                                                                specularSamples: 16, irradianceSize: 4, sheenSize: 8, sheenSamples: 16},
                                              panorama: false)

        var scene = tracedScene(layers)
        if materialFactors
        {
            for ref material in scene.materials
            {
                let emission = emitters ? material.emissive * material.emissiveStrength : Vector3{}
                let transmission = material.diffuseTransmission
                deref material = Material{baseColor: material.baseColor, metallic: material.metallic, emissive: emission,
                                          roughness: material.roughness, doubleSided: material.doubleSided}
                if sheets
                {
                    material.diffuseTransmission = transmission
                }
            }
        }

        if unlit
        {
            for ref material in scene.materials
            {
                material.unlit = true
            }
        }

        expect result.renderer.upload(ref scene)
        settleUploadedImages(result.renderer)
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
        for _ in 2
        {
            expect result.renderer.render(ref result.world, camera, result.target, {0, 0, 0, 1})
        }

        Swag.require(result.renderer.rayScene.frame.hasTop() == gpu.features().rayQuery)
        result.trace = result.renderer.rayScene.tables()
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

    // Runs a pass, and returns the image of half floats that it writes, to which `place` gives a descriptor.
    mtd run!{T}(shaders: ShaderSources, push: T, place: func||(*T, u32), width, height: u32)->Array!{f32}
    {
        let gpu: IDevice = .device
        let image        = expect gpu.createTexture({width: width, height: height, format: .Rgba16Float, mipmaps: false, storage: true}, [])
        var constants    = push
        place(ref constants, (expect gpu.createStorageTextureDescriptor(image, 0)).index)
        var list: CommandList
        list.setPipeline(expect gpu.createComputePipeline({shaders: shaders, pushConstantBytes: cast(u32, #sizeof(T))}))
        list.setPushConstants(constants)
        list.dispatch((width + 7) / 8, (height + 7) / 8, 1)
        discard expect submitList(gpu, ref list)
        var bytes: Array!{u8}
        expect gpu.readTextureBytes({texture: image}, ref bytes)
        var result: Array!{f32}
        for half in Swag.makeSlice(cast([*] const u16, bytes.toSlice().buffer), bytes.count / 2)
        {
            let value = Gpu.halfToFloat(half)
            Swag.require(value == value, "a texel is not a number")
            result.add(value)
        }

        return result
    }

    private func tracedScene(layers: TracedLayers)->Scene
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

        if layers == .Cutouts or layers == .Opaque
        {
            for ref material in result.materials
            {
                material.transmission = 0
                if layers == .Opaque
                {
                    material.alphaMode       = .Opaque
                    material.shadowless      = false
                    material.frontFaceShadow = false
                }
            }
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
