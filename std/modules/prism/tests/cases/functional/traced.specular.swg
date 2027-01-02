#global private

using Core, Core.Math, Prism.Shading

const ReadSpecular = """
    struct SpecularPush
    {
        scene: TraceScene
        tables: U32x4
        params: U32x4
    }

    #[Swag.Shader.Compute(2)]
    func readSpecular(push: SpecularPush)
    {
        let pixel = Swag.Shader.globalInvocationId().x
        let direction: F32x3 = [0, 0, -1]
        var tracer = Tracer!{.None}{scene: push.scene}
        let hit = tracer.closest([0.25 + 0.5 * cast(f32, pixel), 0.1, 1], direction, 2)
        var surface = hit.isFound() ? push.scene.surface!{.None}(hit, direction) : TraceSurface{specular: -1}
        let write = imageAt!{.Rgba32F}(push.tables.x)
        Swag.Shader.store(write, [cast(s32, pixel), 0], withAlpha(surface.dielectricF0, surface.specular))

        let color = pixel == 0 ? splat3(0.04) : surface.dielectricF0
        let roundTrip = EmissivePush.unpackedDielectric(EmissivePush.packedDielectric(color))
        Swag.Shader.store(write, [cast(s32, pixel), 1], withAlpha(roundTrip, 1))

        let view = normalize([1, 0, 0.1])
        let light = normalize([-1, 0, 0.1])
        surface.dielectricF0 = splat3(0)
        let edge = surface.lobes(view, light).specular.x
        surface.metallic = 1
        let metal = surface.lobes(view, light).specular
        Swag.Shader.store(write, [cast(s32, pixel), 2], withAlpha(metal, edge))
    }
    """

// Trace the actual uploaded triangle. Its mask reads alpha through UV0. The
// tint reads the other end of its sRGB texture through the transform of UV2.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {brdfTableSize: 16, brdfTableSamples: 16})
    renderer.settings = cpuRenderSettings()
    renderer.settings.screenSpace.enabled = true
    renderer.settings.tracedReflections.enabled = true

    var scene: Scene
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, [255_u8, 255, 255, 0, 255, 255, 255, 255]))
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, [0_u8, 255, 255, 255, 255, 128, 0, 255]))
    scene.samplers.add({magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    scene.textures.add([{image: 0, sampler: 0}, {image: 1, sampler: 0}])
    var material = Material{metallic: 0, roughness: 0.3, specular: {factor: 0.75, color: {0.5, 0.5, 0.5}}}
    material.setTexture(.Specular, {texture: 0})
    material.setTexture(.SpecularColor, {texture: 1, texCoord: 2, transform: {offset: {0.5, 0}}})
    scene.materials.add(material)

    var mesh: Mesh
    var primitive = Primitive{material: 0}
    primitive.positions.add([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}])
    primitive.indices.add([0_u32, 1, 2])
    primitive.texCoordSets.resize(3)
    primitive.texCoordSets[0].add([{0, 0}, {1, 0}, {0, 1}])
    primitive.texCoordSets[1].add([{0, 1}, {1, 1}, {0, 0}])
    primitive.texCoordSets[2].add([{0.25, 0}, {0.25, 0}, {0.25, 1}])
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    expect renderer.upload(ref scene)
    settleUploadedImages(ref renderer)

    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {})
    let active = renderer.materialBuffers[renderer.drawTableSlot].descriptor.index
    Swag.require(active != 0 and renderer.rayScene.frame.materialTable == active)

    var trial: StageTrial
    trial.device = device
    trial.addImage(2, 3, .Rgba32Float)
    const Restir = #run swagFile("restir.swg", #include("../../../src/renderer/raytracing/shaders/restir.swg"))
    const Compute = #run testStage("readSpecular", ReadSpecular, [], [SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, Restir])
    trial.run!{TestTracePush}({compute: Compute, name: "test.tracedSpecular"}, {scene: renderer.rayScene.tables()}, func(push: *TestTracePush, tables: [..] const u32)
    {
        push.tables.x = tables[0]
    })

    let bytes = trial.results[0].toSlice()
    let values = Swag.makeSlice(cast([*] const F32x4, bytes.buffer), 6)
    let expected: F32x3 = [0.02, 0.02 * decodeSrgb(128.0_f32 / 255), 0]
    Swag.require(Swag.vecAll(Swag.abs(values[0].xyz - expected) < 1e-5) and Swag.vecAll(Swag.abs(values[1].xyz - expected) < 1e-5),
                 Format.toString("specular read (%, %, %, %) and (%, %, %, %)", values[0].x, values[0].y, values[0].z, values[0].w,
                                 values[1].x, values[1].y, values[1].z, values[1].w))
    Swag.require(values[0].w == 0 and values[1].w == 0.75,
                 Format.toString("specular mask values % and %", values[0].w, values[1].w))
    Swag.require(Swag.vecAll(Swag.abs(values[2].xyz - 0.04) < 1e-4))
    Swag.require(Swag.vecAll(Swag.abs(values[3].xyz - expected) < 0.005))
    Swag.require(values[4].w == 0 and values[5].w > 0)
    Swag.require(Swag.vecAll(Swag.abs(values[4].xyz - values[5].xyz) < 1e-5) and values[5].x > 0)
}
