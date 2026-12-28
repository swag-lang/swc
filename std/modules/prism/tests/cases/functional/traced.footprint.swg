#global private

using Core, Core.Math, Prism.Shading

// A circular hit spans one texel of the base chart. The equal-area mappings stretch it over
// sixteen texels along one axis. Their rotated counterpart chooses the same mip.
#test
{
    let b: F32x3 = [2, 0, 0]
    let c: F32x3 = [0, 2, 0]
    let area = Swag.vecCross(b, c)
    let width = 1.0_f32 / 16
    let size: F32x2 = [32, 32]
    let normal = rayFootprint(b, c, area, [0, 0, -1], width).covariance
    var place = MapPlace{area: normal.x, covariance: normal}
    Swag.require(place.mip(size) == 0)
    place.covariance = transformFootprint(normal, [16, 0], [0, 1.0 / 16])
    Swag.require(Math.abs(place.mip(size) - 4) < 1e-5)
    place.covariance = transformFootprint(normal, [0, 1.0 / 16], [16, 0])
    Swag.require(Math.abs(place.mip(size) - 4) < 1e-5)

    // At grazing incidence the ray's extent grows along the ray while its transverse width
    // stays at one texel. The incidence floor limits the long axis to five texels.
    let grazing = rayFootprint(b, c, area, [1, 0, 0], width).covariance
    place.covariance = grazing
    Swag.require(Math.abs(grazing.y - normal.y) < 1e-6)
    Swag.require(Math.abs(place.mip(size) - Math.log2(5_f32)) < 1e-5)

    place.area = 0
    Swag.require(place.mip(size) == 0)
}

const RayMipSource = """
    struct RayMipPush
    {
        scene: TraceScene
        tables: U32x4
        params: U32x4
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(5)]
    func readRayMip(push: RayMipPush)
    {
        let pixel = Swag.Gpu.globalInvocationId().x
        var at = TraceCoordinates{uv: [0.5, 0.5], uvArea: 1.0 / 1024, uvCovariance: [1.0 / 1024, 1.0 / 1024, 0]}
        var color: F32x4
        if pixel < 3
        {
            let flags = pixel == 0 ? 0_u32 : MaterialMapped
            color = pixel == 2 ? push.scene.sampleMap(push.tables.x, push.tables.y, ref at, 0, flags, MapBaseColor) :
                                 push.scene.sampleHitMap(push.tables.x, push.tables.y, ref at, 0, flags, MapBaseColor)
        }
        else
        {
            if pixel == 4
            {
                at.uvArea = 0
            }

            const Flags = (MaterialMapped << MapTransmission) | (MaterialMapped << MapTransmissionColor)
            color = push.scene.diffuseTransmission(0, Flags, ref at)
        }

        Swag.Gpu.store(imageAt!{.Rgba32F}(push.tables.z), [cast(s32, pixel), 0], color)
    }
    """

// Read actual mip colors through the ray shader. Point sampling uses the first resident mip
// even on the stretched mapping, as the visibility path requires.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let sampler = expect gpu.createSampler({mipFilter: .Nearest})
    defer gpu.destroySampler(sampler)
    let entry = expect gpu.createSamplerDescriptor(sampler)
    defer gpu.destroyDescriptor(entry)

    var material: TraceMaterial
    material.mappings[0] = [16, 0, 0, 0]
    material.mappings[1] = [0, 1.0 / 16, 0, 0]
    material.transmission = [1, 1, 1, 1]
    material.transmissionMaps = [0, entry.index, 0, entry.index]
    material.mappings[MapTransmission * 2] = material.mappings[0]
    material.mappings[MapTransmission * 2 + 1] = material.mappings[1]
    material.mappings[MapTransmissionColor * 2] = [4, 0, 0, 0]
    material.mappings[MapTransmissionColor * 2 + 1] = [0, 0.25, 0, 0]
    var mips: Array!{F32x4}
    for level in 6_u32
    {
        let size = 32_u32 >> level
        for _ in size * size
        {
            let code = cast(f32, level + 1) / 8
            mips.add([code, 0, 0, code])
        }
    }

    var trial: StageTrial
    trial.device = device
    trial.add([material])
    trial.addLevels(32, 32, 6, .Rgba32Float, mips.toSlice())
    const TransmissionWord = cast(u32, #offsetof(TraceMaterial.transmissionMaps) / 4)
    trial.links.add({0, TransmissionWord, 1})
    trial.links.add({0, TransmissionWord + 2, 1})
    trial.addImage(5, 1, .Rgba32Float)
    const Compute = #run testStage("readRayMip", RayMipSource, [], [SwagScreenSpace, SwagProbes, SwagRadianceCache, SwagReflections,
                                                                  RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights])
    trial.run!{TestTracePush}({compute: Compute, name: "test.rayMip"}, {}, func|entry|(push: *TestTracePush, tables: [..] const u32)
    {
        push.scene.world.z = tables[0]
        push.tables = [tables[1], entry.index, tables[2], 0]
    })

    let bytes = trial.results[trial.results.count - 1].toSlice()
    let values = Swag.makeSlice(cast([*] const F32x4, bytes.buffer), 5)
    Swag.require(values[0].x == 0.125 and values[1].x == 0.625 and values[2].x == 0.125)
    Swag.require(values[3].x == 0.375 and values[3].w == 0.625, "diffuse transmission must filter its tint and factor in their own charts")
    Swag.require(values[4].x == 0.125 and values[4].w == 0.125)
}

const RayNormalSource = """
    struct RayNormalPush
    {
        scene: TraceScene
        tables: U32x4
        params: U32x4
    }

    #[Swag.Shader(.Compute), Swag.Workgroup(5)]
    func readRayRoughness(push: RayNormalPush)
    {
        let pixel = Swag.Gpu.globalInvocationId().x
        let instance = Swag.min(pixel, 3_u32)
        let surface = push.scene.surface!{.None}({1, instance, 0, [0.25, 0.25]}, [0, 0, -1], pixel == 4 ? 0.0_f32 : 1)
        Swag.Gpu.store(imageAt!{.Rgba32F}(push.tables.x), [cast(s32, pixel), 0], withAlpha(surface.normal, surface.roughness))
    }
    """

// The opposite slopes cancel in XY at the coarse mip. RGB and a separate
// Z plane preserve the missing length. An XY-only map reconstructs unit length.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let sampler = expect gpu.createSampler({magFilter: .Nearest, minFilter: .Nearest, mipFilter: .Nearest})
    let entry = expect gpu.createSamplerDescriptor(sampler)

    func normalLevels!{T}(gpu: IDevice, format: TextureFormat, texels: [..] const T)->u32
    {
        let texture = expect gpu.createTexture({width: 2, height: 1, levels: 2, mipmaps: false, format: format}, [])
        expect gpu.writeTexture({texture: texture, level: 0}, Slice.asBytes!{T}(texels[0 until 2]))
        expect gpu.writeTexture({texture: texture, level: 1}, Slice.asBytes!{T}(texels[2 until 3]))
        return (expect gpu.createTextureDescriptor(texture)).index
    }

    let shift = 0.5 * Swag.sqrt(1 - 0.9_f32 * 0.9_f32)
    let rgb = normalLevels!{F32x4}(gpu, .Rgba32Float, [[0.5 - shift, 0.5, 0.95, 1], [0.5 + shift, 0.5, 0.95, 1], [0.5, 0.5, 0.95, 1]])
    let xy = normalLevels!{F32x2}(gpu, .Rg32Float, [[0.5 - shift, 0.5], [0.5 + shift, 0.5], [0.5, 0.5]])
    let z = normalLevels!{f32}(gpu, .R32Float, [0.95, 0.95, 0.95])

    let identity = TraceRows{[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]}
    var primitives: [4] TracePrimitive
    var instances: [4] TraceInstance
    var materials: [4] TraceMaterial
    for i in 4_u32
    {
        primitives[i].words.z = i
        instances[i] = {identity, identity, [i, 0, 0, 0]}
        materials[i] = {base: [1, 1, 1, 1], surface: [0, 0.1, 1, 1], coverage: [0, 0, 0, 1.5]}
        materials[i].textures.z = i == 1 or i == 2 ? xy : rgb
        materials[i].samplers.z = entry.index
    }
    materials[2].mappings[MapNormal * 2 + 1].w = cast(f32, z)
    materials[3].surface.z = 0.5

    var trial: StageTrial
    trial.device = device
    trial.add!{F32x4}([[0, 0, 0, 0], [0, 0, 1, 0], [1, 0, 0, 1],
                      [1, 0, 0, 1], [0, 0, 1, 0], [1, 0, 0, 1],
                      [0, 1, 0, 0], [0, 0, 1, 1], [1, 0, 0, 1]])
    trial.add!{U32x4}([[0, 1, 2, 0]])
    trial.add(primitives)
    trial.add(instances)
    trial.add(materials)
    trial.add([TraceFrame{}])
    trial.addImage(5, 1, .Rgba32Float)
    const Compute = #run testStage("readRayRoughness", RayNormalSource, [], [SwagScreenSpace, SwagProbes, SwagRadianceCache, SwagReflections,
                                                                           RayScene.SwagRays, RayScene.SwagSurface])
    trial.run!{TestTracePush}({compute: Compute, name: "test.rayRoughness"}, {}, func(push: *TestTracePush, tables: [..] const u32)
    {
        push.scene.geometry = [0, tables[0], tables[1], tables[2]]
        push.scene.world = [0, tables[3], tables[4], tables[5]]
        push.tables.x = tables[6]
    })

    let bytes = trial.results[trial.results.count - 1].toSlice()
    let values = Swag.makeSlice(cast([*] const F32x4, bytes.buffer), 5)
    let variance = (1 - 0.9068_f32) / 0.9068
    let wide = Swag.sqrt(Swag.sqrt(0.0001 + variance))
    let halfScale = Swag.sqrt(Swag.sqrt(0.0001 + variance * 0.25))
    Swag.require(Math.abs(values[0].w - wide) < 1e-5 and values[0].z == 1)
    Swag.require(values[1].w == 0.1 and values[1].z == 1)
    Swag.require(values[2].w == values[0].w and values[2].z == 1)
    Swag.require(Math.abs(values[3].w - halfScale) < 1e-5 and values[3].z == 1)
    let tilted = -shift / Swag.sqrt(shift * shift + 0.81)
    Swag.require(values[4].w == 0.1 and Math.abs(values[4].x - tilted) < 1e-5)
}
