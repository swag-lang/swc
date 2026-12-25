#global private

using Core, Core.Math

// What the forward passes read in these tests: three waves of triangles, a record of each kind, and maps with levels.
struct SurfaceStand
{
    const Size  = 48_u32
    const Cells = 10_u32
    const Maps  = 5_u32

    renderer: Renderer
    push:     ForwardConstants
    vertices: BufferHandle
    streams:  BufferHandle
    indices:  BufferHandle
    slots:    u32
    count:    u32
}

func storageEntry!{T}(gpu: IDevice, values: [..] const T)->u32
{
    let bytes  = Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))
    let buffer = expect gpu.createBuffer(BufferDesc{size: bytes.count, usage: .Storage, memory: .Upload}, bytes)
    return (expect gpu.createBufferDescriptor(buffer, 0, 0)).index
}

// Returns the material that the tests draw, with a value for each of its features.
func standMaterial()->Material
{
    var result = Material{baseColor: {0.9, 0.7, 0.8, 0.95}, metallic: 0.8, roughness: 0.6, normalScale: 0.7, occlusionStrength: 0.8, ior: 1.45, alphaCutoff: 0.2,
                          emissive: {0.2, 0, 0.1}, emissiveStrength: 2, transmission: 0.7}
    result.specular                   = {factor: 0.8, color: {0.9, 0.6, 1}}
    result.diffuseTransmission        = {factor: 0.6, color: {0.5, 0.9, 0.7}}
    result.volume.thickness           = 0.3
    result.volume.attenuationDistance = 0.8
    result.volume.attenuationColor    = {0.4, 0.8, 0.9}
    for slot in TextureSlotCount
    {
        result.textures[slot].texCoord         = cast(u32, slot) & 1
        result.textures[slot].transform.offset = {cast(f32, slot) * 0.07, 0.2}
        result.textures[slot].transform.scale  = {1.3, 0.8}
    }

    return result
}

impl SurfaceStand
{
    // Creates what the draws read on `gpu`.
    func create(gpu: IDevice)->SurfaceStand
    {
        var result: #returntype
        result.renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 16, cook: {enabled: false}})

        var random:   Random.Generator
        var vertices: Array!{Vertex}
        var streams:  Array!{f32}
        var indices:  Array!{u32}
        random.seedU32(7)
        for y in Cells + 1
        {
            for x in Cells + 1
            {
                let u = cast(f32, x) / cast(f32, Cells)
                let v = cast(f32, y) / cast(f32, Cells)
                vertices.add({{u * 2 - 1, v * 2 - 1, Math.sin(u * 5 + v * 3) * 0.3}, {random.nextF32(-0.5, 0.5), random.nextF32(-0.5, 0.5), 2}, {u, v},
                              x == 0 ? Vector4{} : Vector4{1, random.nextF32(-0.3, 0.3), 0.2, x & 1 ? 1.0_f32 : -1}})
                streams.add([v, u, random.nextF32(0.5, 1), random.nextF32(0.5, 1), random.nextF32(0.5, 1), random.nextF32(0.7, 1)])
                if x < Cells and y < Cells
                {
                    let corner = y * (Cells + 1) + x
                    indices.add([corner, corner + 1, corner + Cells + 2, corner, corner + Cells + 2, corner + Cells + 1])
                }
            }
        }

        result.vertices = expect gpu.createBuffer(BufferDesc{size: vertices.count * #sizeof(Vertex), usage: .Vertex}, Swag.makeSlice(cast([*] const u8, vertices.toSlice().buffer), vertices.count * #sizeof(Vertex)))
        result.streams  = expect gpu.createBuffer(BufferDesc{size: streams.count * 4, usage: .Vertex}, Swag.makeSlice(cast([*] const u8, streams.toSlice().buffer), streams.count * 4))
        result.indices  = expect gpu.createBuffer(BufferDesc{size: indices.count * 4, usage: .Index}, Swag.makeSlice(cast([*] const u8, indices.toSlice().buffer), indices.count * 4))
        result.count    = cast(u32, indices.count)

        // The second instance is mirrored, and the third one flat, so that its normals need the plane that is left.
        var draws:    [3] DrawRecord
        var previous: [3] Matrix4x4
        for ref draw, i in draws
        {
            let scale = i == 1 ? Vector3{-0.8, 0.9, 1} : i == 2 ? Vector3{0.9, 0.9, 0} : Vector3{1, 0.7, 1.2}
            draw.model           = Matrix4x4.createScale(scale).multiplied(Matrix4x4.createTranslation({cast(f32, i) * 0.9 - 0.9, cast(f32, i) * 0.3 - 0.2, cast(f32, i) * -0.6}))
            draw.normalMatrix[0] = {i == 2 ? 0 : 1 / scale.x, 0, 0, i == 2 ? 0 : 1}
            draw.normalMatrix[1] = {0, i == 2 ? 0 : 1 / scale.y, 0, i == 1 ? -1 : 1}
            draw.normalMatrix[2] = {0, 0, i == 2 ? 1 : 1 / scale.z, 0}
            previous[i]          = draw.model.multiplied(Matrix4x4.createTranslation({0.05, -0.02, 0.1}))
        }

        // A device needs a power of two for the levels.
        var maps: [Maps] u32
        for ref map in maps
        {
            var texels: Array!{u8}
            for i in 32 * 32 * 4
            {
                texels.add(cast(u8, 128 + cast(s32, Math.sin(cast(f32, i % 128) * 0.1 + cast(f32, i / 128) * 0.3 + cast(f32, i & 3)) * 100) + cast(s32, random.nextU32() % 20)))
            }

            deref map = (expect gpu.createTextureDescriptor(expect gpu.createTexture({width: 32, height: 32, format: .Rgba8, mipmaps: true}, texels.toSlice()))).index
        }

        let sampler = (expect gpu.createSamplerDescriptor(expect gpu.createSampler({magFilter: .Linear, minFilter: .Linear, mipFilter: .Linear}))).index
        var materials: [2] MaterialRecord
        for ref material in materials
        {
            deref material = MaterialRecord.from(standMaterial())
            for ref map, slot in material.maps
            {
                deref map = {maps[slot % Maps], sampler}
            }
        }

        // The normal map has a companion, and the emissive one shows a view.
        materials[0].textures[cast(u64, TextureSlot.Normal)].row1.w = cast(f32, maps[2])
        materials[0].emissive.w = cast(f32, 1_u32 << cast(u32, TextureSlot.Emissive) | 1_u32 << cast(u32, TextureSlot.BaseColor))

        // The cells of the grid of the decals have the two of them, or one, or none.
        const GridCells = 3 * 4 * 5_u32
        const First     = 3 + GridCells + 2
        var decals: Array!{Vector4}
        decals.resize(3 + GridCells)
        decals[0] = {-2, -1.5, -2, 0}
        decals[1] = {0.75, 1.3, 1.6, 0}
        decals[2] = {3, 4, 5, 0}
        for i in GridCells
        {
            let begin = First - (i % 7 == 0 ? 1_u32 : 2)
            decals[3 + i] = {cast #bit (f32, begin), cast #bit (f32, i % 11 == 5 ? begin : First), 0, 0}
        }

        decals.add([Vector4{cast #bit (f32, First), 0, 0, 0}, Vector4{cast #bit (f32, First + 4), 0, 0, 0}])
        for i in 2
        {
            decals.add([Vector4{0, 0, 0.8, 0}, Vector4{0, 1.5, 0, 0.2}, i == 0 ? Vector4{0.9, 0.5, 0, 0.1} : Vector4{1.2, 0.2, 0, -0.4}, Vector4{1, 0, i == 0 ? 0 : 1.1, 0}])
        }

        materials[0].attenuationColor.w = cast(f32, storageEntry(gpu, decals.toSlice()))

        let view       = Matrix4x4.createLookAt({0.3, 0.5, 3}, {}, {0, 1, 0})
        let projection = Matrix4x4.createPerspective(0.9, 1, 1, 50)
        var frame: FrameRecord
        frame.viewProjection           = view.multiplied(projection)
        frame.inverseViewProjection    = frame.viewProjection.inverted()
        frame.cameraPosition           = {0.3, 0.5, 3, 1}
        frame.viewport                 = {cast(f32, Size), cast(f32, Size), 0, -0.5}
        frame.unjitteredViewProjection = frame.viewProjection
        frame.previousViewProjection   = Matrix4x4.createLookAt({0.35, 0.45, 3.1}, {}, {0, 1, 0}).multiplied(projection)
        frame.previousTransforms[0]    = storageEntry(gpu, previous)
        result.slots                   = storageEntry(gpu, [2_u32, 0, 1])
        result.push                    = {drawTable: storageEntry(gpu, draws), materialTable: storageEntry(gpu, materials), frameRecord: storageEntry(gpu, [frame]), drawSlots: result.slots,
                                          levelFade: 0.6, casterOffset: 0.5, visibilityDraw: 7}
        return result
    }
}

// Copies one image of a target to floats.
const ReadColorFragment = """

    PRISM_PUSH_CONSTANTS { uint image; uint isInteger; } pc;
    layout(location = 0) out vec4 fragment;
    void main()
    {
        ivec2 at = ivec2(gl_FragCoord.xy);
        fragment = pc.isInteger != 0u ? vec4(texelFetch(prismUTexture2D(pc.image), at, 0)) : texelFetch(prismTexture2D(none, pc.image, 1), at, 0);
    }

    """

struct ReadColorConstants
{
    image:     u32
    isInteger: u32
}

// Draws the variants `keys` in both languages, and compares the depth and every image that they write. When they are beside each other
// on a device in Swag, nothing can differ.
func compareSurfaces(keys: [..] const u64, passes: [..] const ShadingPass, isBeside: bool = false)
{
    var twins: ShaderTwins
    twins.tolerance = isBeside ? 0.0_f32 : 2e-3
    twins.strays    = isBeside ? 0 : 6
    for language in [ShaderLanguage.Glsl, .Swag]
    {
        let device = expect CpuDevice.open({cacheDirectory: testShaderDirectory(), checkShaders: true, shaderLanguage: isBeside ? .Swag : language})
        defer CpuDevice.close(device)
        let gpu:      IDevice = device
        let readback: ITargetTexelReadback = device
        let isSwag = language == .Swag
        var stand  = SurfaceStand.create(gpu)
        for pass in passes
        {
            for bits in keys
            {
                let key   = ShaderKey.forPass(bits, pass, false, false)
                let texts = stand.renderer.forwardShaders(key)
                Swag.require(not texts.swagVertex.isEmpty() and not texts.swagFragment.isEmpty(), "the variant is not in the two languages")

                var desc = PipelineDesc{shaders: {texts.vertex, texts.fragment, name: "test.surface"}, cullMode: .None}
                if isSwag
                {
                    desc.shaders.swagVertex   = texts.swagVertex
                    desc.shaders.swagFragment = texts.swagFragment
                }

                let attributes = forwardAttributes(key)
                desc.attributes        = attributes.toSlice()
                desc.pushConstantBytes = #sizeof(ForwardConstants)
                var target = TargetDesc{width: SurfaceStand.Size, height: SurfaceStand.Size, format: .Rgba32Float, sampled: true, sampledDepth: true}
                if pass == .GBuffer
                {
                    target.colorCount      = key.has(ShaderKey.VisibilityBit) ? 4 : 3
                    target.extraFormats[0] = .Rgba32Float
                    target.extraFormats[1] = .Rgba32Float
                    target.extraFormats[2] = VisibilityPass.Format
                }

                if pass == .Visibility
                {
                    target.format = VisibilityPass.Format
                }

                desc.attachments = {color: target.format, samples: 1, depth: true, colorCount: target.colorCount, extraColors: target.extraFormats}
                let drawn = expect gpu.createTarget(target)
                var list: CommandList
                list.beginPass(drawn, {0, 0, 0, 0})
                list.setPipeline(expect gpu.createPipeline(desc))
                list.setPushConstants(stand.push)
                list.setVertexBuffer(0, stand.vertices, #sizeof(Vertex))
                list.setVertexBuffer(1, stand.streams, 24)
                list.setIndexBuffer(stand.indices, .U32)
                list.drawIndexed(stand.count, instances: 3)
                list.endPass()
                discard expect submitList(gpu, ref list)

                for i in target.colorCount + 1
                {
                    let isDepth   = i == target.colorCount
                    let isInteger = not isDepth and target.colorFormat(i) == VisibilityPass.Format
                    let image     = isDepth ? expect gpu.createTargetDepthDescriptor(drawn) : expect gpu.createTargetColorDescriptor(drawn, i)
                    let shown     = expect gpu.createTarget({width: target.width, height: target.height, format: .Rgba32Float})
                    var show: CommandList
                    show.beginPass(shown, {})
                    show.setPipeline(expect gpu.createPipeline({shaders: {Renderer.FullScreenShader, ReadColorFragment, name: "test.ReadColor"},
                                                                cullMode: .None,
                                                                depthTest: false,
                                                                attachments: {color: .Rgba32Float, samples: 1},
                                                                pushConstantBytes: #sizeof(ReadColorConstants)}))
                    show.setPushConstants(ReadColorConstants{image.index, isInteger ? 1 : 0})
                    show.draw(3)
                    show.endPass()
                    discard expect submitList(gpu, ref show)
                    var texels = expect readback.readTargetTexels(shown)
                    if isDepth
                    {
                        let floats = cast([*] const f32, texels.toSlice().buffer)
                        var count  = 0_u32
                        for texel in texels.count / 16 where floats[texel * 4] < 1
                        {
                            count += 1
                        }

                        Swag.require(count > SurfaceStand.Size * SurfaceStand.Size / 8, "the surfaces show")
                    }

                    twins.keep(#move texels, isSwag)
                }
            }
        }
    }

    twins.compareRuns()
}

const TwoSets     = 1_u64 << ShaderKey.TexCoordShift
const Mask        = 1_u64 << ShaderKey.AlphaShift
const Blend       = 2_u64 << ShaderKey.AlphaShift
const Transformed = cast(u64, MaterialFeatures.TextureTransform) << ShaderKey.FeatureShift

// The G-buffer of the materials, map by map and feature by feature, is the same in the two languages.
#test
{
    func ofFeature(feature: MaterialFeatures)->u64 => cast(u64, feature) << ShaderKey.FeatureShift
    func ofSlot(slot: TextureSlot)->u64 => 1_u64 << cast(u64, slot)
    let core = ofSlot(.BaseColor) | ofSlot(.MetallicRoughness) | ofSlot(.Normal)
    compareSurfaces([0_u64, core, core | Mask | TwoSets | Transformed | ShaderKey.VertexColorBit, core | ShaderKey.LevelFadeBit | ShaderKey.FlatNormalBit,
                     core |
                     ofSlot(.Occlusion) |
                     ShaderKey.SharedOcclusionRoughnessBit |
                     ShaderKey.DielectricBit |
                     ShaderKey.VisibilityBit, core | ShaderKey.DecalBit,
                     ofFeature(.Unlit), ofFeature(.Specular) | ofSlot(.Specular) | ofSlot(.SpecularColor),
                     ofFeature(.Transmission) |
                     ofFeature(.DiffuseTransmission) |
                     ofSlot(.Transmission) |
                     ofSlot(.DiffuseTransmission),
                     ofSlot(.Emissive) |
                     ofSlot(.BaseColor) |
                     ofSlot(.Opacity) |
                     ShaderKey.ViewTexturesBit],
                    [ShadingPass.GBuffer])
}

// The passes that only decide the coverage, and the filter of the lamps, are the same in the two languages.
#test
{
    let maps = 1_u64 | 1_u64 << cast(u64, TextureSlot.Opacity)
    compareSurfaces([0_u64, ShaderKey.LevelFadeBit, Mask | maps, Mask | maps | Transformed | TwoSets | ShaderKey.LevelFadeBit, Mask, Blend | maps],
                    [ShadingPass.Depth, .Shadow, .Visibility, .Picking, .TransmissionDepth])
    compareSurfaces([0_u64, Mask, Blend, cast(u64, MaterialFeatures.Transmission) << ShaderKey.FeatureShift], [ShadingPass.ShadowFilter])
}

// A pass finds the depth of a pass in the other language, to the last bit.
#test
{
    compareSurfaces([0_u64, ShaderKey.FlatNormalBit | ShaderKey.LevelFadeBit], [ShadingPass.Depth, .Visibility], isBeside: true)
}

// Every variant of the coverage in several samples compiles in Swag.
#test
{
    let device = expect CpuDevice.open({cacheDirectory: testShaderDirectory(), shaderLanguage: .Swag})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var stand        = SurfaceStand.create(gpu)
    let key          = ShaderKey.forPass(Mask | 1, .Depth, false, true)
    Swag.require(key.has(ShaderKey.MultisampleBit))
    let pipeline = expect stand.renderer.compile(key)
    Swag.require(pipeline.id != 0)
}
