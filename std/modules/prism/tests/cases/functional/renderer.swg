#global private

using Core, Core.Math, Gpu.Vulkan

#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    let before   = renderer.resetViewPasses()
    before.paneKeys.add(10)
    before.blendKeys.add(20)
    let panes = before.paneKeys.buffer
    let blend = before.blendKeys.buffer

    let after = renderer.resetViewPasses()
    Swag.require(after.paneKeys.isEmpty() and after.paneKeys.buffer == panes)
    Swag.require(after.blendKeys.isEmpty() and after.blendKeys.buffer == blend)
}

// Two disjoint glass groups fit the ray budget even when their full bounds do not.
#test
{
    let left       = TransmissionRegion{16, 32, 128, 144}
    let right      = TransmissionRegion{448, 24, 560, 136}
    var horizontal = [right, left]
    let across     = GlassRefractionPass.chooseRegions(horizontal, left.united(right))
    Swag.require(across[0] == left and across[1] == right)

    let top      = TransmissionRegion{32, 16, 144, 128}
    let bottom   = TransmissionRegion{24, 448, 136, 560}
    var vertical = [top, bottom]
    let down     = GlassRefractionPass.chooseRegions(vertical, top.united(bottom))
    Swag.require(down[0] == top and down[1] == bottom)

    let large       = TransmissionRegion{16, 24, 560, 144}
    var overlapping = [large, right]
    let fallback    = GlassRefractionPass.chooseRegions(overlapping, large)
    Swag.require(fallback[0].isEmpty() and fallback[1].isEmpty())
}

// What one recorded draw binds and pushes.
struct RecordedDraw
{
    pipeline:   u64                        // Pipeline id.
    mirrored:   bool                       // Winding recorded with the pipeline binding.
    vertices:   u64                        // Vertex buffer id.
    stride:     u32                        // Bytes between two vertices.
    constants:  Shading.ForwardPush        // Push constants of the draw.
    textures:   [TextureSlotCount] u64     // Texture id of each map of its material, zero for none; filled by `recordedDraws`.
    samplers:   [TextureSlotCount] u64     // Sampler id read with each texture.
    indexCount: u32                        // Indices drawn.
}

// Byte offsets of the normal and the tangent in one vertex of the forward pipeline.
const NormalOffset  = 12_u64
const TangentOffset = 32_u64

// Returns the draws of the last pass of `device` into the scene color, with what each one binds
// and the maps of its material.
func recordedDraws(device: RecordingDevice)->Array!{RecordedDraw}
{
    var result = drawsOf(device.lastPassInto(.Rgba16Float))
    for ref draw in result
    {
        let record = materialRecord(device, draw)
        for slot in TextureSlotCount
        {
            draw.textures[slot] = entryId(device, .Texture, record.maps[slot].x)
            draw.samplers[slot] = entryId(device, .Sampler, record.maps[slot].y)
        }
    }

    return result
}

// Returns the draws of `pass`, with what each one binds and pushes.
func drawsOf(pass: RecordedSubmission)->Array!{RecordedDraw}
{
    var result: #returntype
    var draw:   RecordedDraw
    for command in pass.commands
    {
        switch command.kind
        {
        case .SetPipeline:
            draw.pipeline = command.pipeline.id
            draw.mirrored = command.slot != 0

        case .SetVertexBuffer:
            draw.vertices = command.buffer.id
            draw.stride   = command.stride

        case .SetPushConstants where command.dataSize == #sizeof(Shading.ForwardPush):

            // The light grid pushes its own, shorter constants once per pass.
            Memory.copy(ref draw.constants, (unwrap pass.uniforms.buffer) + command.dataOffset, #sizeof(Shading.ForwardPush))

        case .DrawIndexed:
            draw.indexCount = command.count
            result.add(draw)

        default:
            break
        }
    }

    return result
}

// Returns the id of the resource of entry `index` of the table of `kind`, zero for the null entry.
func entryId(device: RecordingDevice, kind: DescriptorKind, index: u32)->u64
{
    return index ? device.tables[cast(u32, kind)][index].id : 0
}

// Returns the material record `draw` reads from the material table.
func materialRecord(device: RecordingDevice, draw: RecordedDraw)->Shading.MaterialConstants
{
    let buffer = entryId(device, .Buffer, draw.constants.materialTable)
    Swag.require(buffer != 0)
    let bytes  = device.contents[buffer - 1]
    let offset = cast(u64, draw.constants.material) * #sizeof(Shading.MaterialConstants)
    Swag.require(offset + #sizeof(Shading.MaterialConstants) <= bytes.count)
    var result: Shading.MaterialConstants
    Memory.copy(ref result, (unwrap bytes.buffer) + offset, #sizeof(Shading.MaterialConstants))
    return result
}

// Returns the texture unit of `slot`.
func unit(slot: TextureSlot)->u32 => cast(u32, slot)

// Returns the frame record of the last forward pass of `device`.
func forwardUniforms(device: RecordingDevice)->Array!{u8} => device.frameRecordOf(device.lastPassInto(.Rgba16Float))

// Reads a float at `offset` in `bytes`.
func readF32(bytes: [..] const u8, offset: u64)->f32
{
    let word = Math.make32(bytes[offset + 3], bytes[offset + 2], bytes[offset + 1], bytes[offset])
    return cast #bit(f32, word)
}

// Reads three floats at `offset` in `bytes`.
func readVector3(bytes: [..] const u8, offset: u64)->Vector3
{
    return {readF32(bytes, offset), readF32(bytes, offset + 4), readF32(bytes, offset + 8)}
}

// Reads four floats at `offset` in `bytes`.
func readVector4(bytes: [..] const u8, offset: u64)->Vector4
{
    return {readF32(bytes, offset), readF32(bytes, offset + 4), readF32(bytes, offset + 8), readF32(bytes, offset + 12)}
}

// Returns a triangle in the XY plane facing +Z, with `material`.
func triangle(material: u32)->Primitive
{
    var result:  #returntype
    let corners: [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices: [3] u32     = [0, 1, 2]
    result.positions.add(corners)
    result.indices.add(indices)
    result.material = material
    return result
}

// Adds a root node that places a new mesh made of `primitive`.
func place(scene: *Scene, primitive: #move Primitive)
{
    var mesh: Mesh
    mesh.primitives.add(#move primitive)
    scene.nodes.add(Node{mesh: cast(u32, scene.meshes.count)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    scene.meshes.add(#move mesh)
}

// Uploads `scene` on `device`, extracts its render world, and renders it once into a new target.
func render(device: *RecordingDevice, renderer: *Renderer, scene: *const Scene)
{
    let gpu: IDevice = device
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
}

// Returning to a copied world restores its model transforms in the shared draw table.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.neutralLighting = true
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var scene = screenCube()
    expect renderer.upload(ref scene)
    var first: RenderWorld
    first.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let instance = first.instanceOf(0)
    let initial  = first.transforms[instance.slot]
    expect renderer.render(ref first, camera, target, {})
    requireMatrix(matrixOf(renderer.drawTable().records[instance.slot].model), initial, 0)

    var second = first
    let moved  = Matrix4x4.createTranslation({1, 2, 3})
    second.setTransform(instance, moved)
    expect renderer.render(ref second, camera, target, {})
    requireMatrix(matrixOf(renderer.drawTable().records[instance.slot].model), moved, 0)
    expect renderer.render(ref first, camera, target, {})
    requireMatrix(matrixOf(renderer.drawTable().records[instance.slot].model), initial, 0)

    scene.nodes[0].translation = {4, 5, 6}
    discard first.refresh(ref scene, [0])
    expect renderer.render(ref first, camera, target, {})
    requireMatrix(matrixOf(renderer.drawTable().records[instance.slot].model), Matrix4x4.createTranslation({4, 5, 6}), 0)
}

// The variant of a surface shader, as the text of its fragment stage names it.
struct SurfaceVariant
{
    key:     ShaderKey
    options: Shading.SurfaceOptions
}

func variantOf(fragment: string)->SurfaceVariant
{
    let line = Tokenize.split(fragment[0 until Utf8.indexOf(fragment, "\n")], " ")
    Swag.require(line.count == 4, "a surface shader has two arguments")
    return {{(expect StrConv.parseU64(line[2])).value}, {(expect StrConv.parseU64(line[3])).value}}
}

func hasMap(variant: SurfaceVariant, slot: TextureSlot)->bool => (variant.key.textureMask() >> cast(u32, slot)) & 1 == 1

// Each image gets one texture per role materials read it in, sRGB for colors and linear for
// data; a material binds only the textures it has, each with the device sampler of its glTF
// sampler, and its shader is compiled for exactly those textures.
#test
{
    var scene: Scene
    for _ in 3
    {
        let white: [4] u8 = [255, 255, 255, 255]
        scene.images.add(Pixel.Image.create(1, 1, .RGBA8, white))
    }

    // Texture `n` reads image `n`; texture 9 does not exist. Texture 1 clamps.
    scene.samplers.add(Sampler{wrapS: .ClampToEdge, wrapT: .MirroredRepeat, minFilter: .Nearest, mipmapFilter: .None})
    for image in 3
    {
        scene.textures.add(Texture{image: cast(u32, image), sampler: image == 1 ? 0 : NoSampler})
    }

    with var mapped = Material{normalScale: 0.5}
    {
        .setTexture(.BaseColor, {texture: 0})
        .setTexture(.Normal, {texture: 0})
        .setTexture(.Emissive, {texture: 1})
    }

    with var partial = Material{normalScale: 0.7}
    {
        .setTexture(.BaseColor, {texture: 1})
        .setTexture(.Occlusion, {texture: 1})
        .setTexture(.MetallicRoughness, {texture: 9})
    }

    scene.materials.add(mapped)
    scene.materials.add(partial)
    place(ref scene, triangle(0))
    place(ref scene, triangle(1))

    var device: RecordingDevice
    var renderer = studioRenderer(ref device)
    render(ref device, ref renderer, ref scene)

    let memory = renderer.memoryReport()
    Swag.require(memory.meshResident > 0)
    Swag.require(memory.imageResident == 4 * 4)

    let draws = recordedDraws(device)
    Swag.require(draws.count == 2)
    let firstColor  = draws[0].textures[unit(.BaseColor)]
    let firstData   = draws[0].textures[unit(.Normal)]
    let secondColor = draws[0].textures[unit(.Emissive)]
    let secondData  = draws[1].textures[unit(.Occlusion)]
    Swag.require(device.texture(firstColor).format == .Rgba8Srgb and device.texture(firstData).format == .Rgba8)
    Swag.require(device.texture(secondColor).format == .Rgba8Srgb and device.texture(secondData).format == .Rgba8)
    Swag.require(device.texture(firstColor).levels == 1 and device.texture(firstColor).mipmaps)

    var first, second: [TextureSlotCount] u64
    first[unit(.BaseColor)]  = firstColor
    first[unit(.Normal)]     = firstData
    first[unit(.Emissive)]   = secondColor
    second[unit(.BaseColor)] = secondColor
    second[unit(.Occlusion)] = secondData
    for unit in TextureSlotCount
    {
        Swag.require(draws[0].textures[unit] == first[unit])
        Swag.require(draws[1].textures[unit] == second[unit])
    }

    // A texture without a sampler reads trilinearly and anisotropically, repeating; the glTF
    // sampler of texture 1 becomes a device sampler.
    let plain = device.sampler(draws[0].samplers[unit(.BaseColor)])
    Swag.require(plain.addressU == .Repeat and plain.mipFilter == .Linear and plain.maxAnisotropy == 16)
    let clamped = device.sampler(draws[1].samplers[unit(.BaseColor)])
    Swag.require(clamped.addressU == .ClampToEdge and clamped.addressV == .MirroredRepeat)
    Swag.require(clamped.minFilter == .Nearest and clamped.mipFilter == .None and clamped.maxAnisotropy == 1)
    Swag.require(draws[0].samplers[unit(.Emissive)] == draws[1].samplers[unit(.BaseColor)])

    // Each shader reads only the maps of its material.
    let mappedShader  = variantOf(device.pipeline(draws[0].pipeline).fragment)
    let partialShader = variantOf(device.pipeline(draws[1].pipeline).fragment)
    Swag.require(hasMap(mappedShader, .BaseColor) and hasMap(mappedShader, .Normal))
    Swag.require(hasMap(mappedShader, .Emissive) and not hasMap(mappedShader, .Occlusion))
    Swag.require(hasMap(partialShader, .Occlusion) and not hasMap(partialShader, .MetallicRoughness))

    Swag.require(materialRecord(device, draws[0]).surface.z == 0.5)
    Swag.require(materialRecord(device, draws[1]).surface.z == 0.7)
}

// Packed ORM channels share a lookup only when both maps are resident and address the
// same texel. The same image may also be used with an independent UV set or transform.
#test
{
    var material  = Material{metallic: 0}
    let roughness = TextureRef{texture: 1}
    material.setTexture(.MetallicRoughness, roughness)
    material.setTexture(.Occlusion, roughness)
    let roughnessMask = 1_u32 << cast(u32, TextureSlot.MetallicRoughness)
    let both          = roughnessMask | (1_u32 << cast(u32, TextureSlot.Occlusion))
    let shared        = ShaderKey{ShaderKey.ofMaterial(material, both)}
    Swag.require(shared.has(ShaderKey.SharedOcclusionRoughnessBit) and shared.has(ShaderKey.DielectricBit))
    Swag.require((ShaderKey.ofMaterial(material, roughnessMask) & ShaderKey.SharedOcclusionRoughnessBit) == 0)

    var ao = roughness
    ao.texCoord = 1
    material.setTexture(.Occlusion, ao)
    Swag.require((ShaderKey.ofMaterial(material, both) & ShaderKey.SharedOcclusionRoughnessBit) == 0)
    ao.texCoord = 0
    ao.transform.offset.x = 0.25
    material.setTexture(.Occlusion, ao)
    material.metallic = 0.25
    let separate = ShaderKey{ShaderKey.ofMaterial(material, both)}
    Swag.require(not separate.has(ShaderKey.SharedOcclusionRoughnessBit) and not separate.has(ShaderKey.DielectricBit))
}

// A primitive without a material draws single-sided with the default white surface.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))
    scene.materials.add(Material{baseColor: {0, 1, 0, 1}, doubleSided: true})
    place(ref scene, triangle(0))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    render(ref device, ref renderer, ref scene)

    let draws = recordedDraws(device)
    Swag.require(draws.count == 2 and draws[0].pipeline != draws[1].pipeline)
    Swag.require(vector4Of(materialRecord(device, draws[0]).baseColor).isEqualEpsilon({1, 1, 1, 1}))
    Swag.require(vector4Of(materialRecord(device, draws[1]).baseColor).isEqualEpsilon({0, 1, 0, 1}))
    Swag.require(device.pipeline(draws[0].pipeline).cullMode == .Back)
    Swag.require(device.pipeline(draws[1].pipeline).cullMode == .None)
    Swag.require(device.pipeline(draws[0].pipeline).frontFace == .CounterClockwise)
}

// A node mirrored by a negative scale draws with clockwise front faces, in its own culling mode,
// and a node mirrored twice, through its parent too, draws like an unmirrored one. Draws are
// grouped by pipeline, so the unmirrored ones come first.
#test
{
    var scene: Scene
    scene.materials.add(Material{doubleSided: true})
    place(ref scene, triangle(NoMaterial))
    place(ref scene, triangle(NoMaterial))
    place(ref scene, triangle(0))
    place(ref scene, triangle(NoMaterial))
    scene.nodes[1].scale = {-1, 1, 1}
    scene.nodes[2].scale = {1, 1, -1}
    scene.nodes[3].scale = {-1, -1, 1}

    for dynamic in [false, true]
    {
        var device: RecordingDevice
        device.featureSet.dynamicFrontFace = dynamic
        var renderer = expect Renderer.create(ref device, {quality: .Reference})
        render(ref device, ref renderer, ref scene)

        let draws = recordedDraws(device)
        Swag.require(draws.count == 4)
        let plain    = device.pipeline(draws[0].pipeline)
        let twice    = device.pipeline(draws[1].pipeline)
        let mirrored = device.pipeline(draws[2].pipeline)
        let twoSided = device.pipeline(draws[3].pipeline)
        let winding = dynamic ? FrontFace.CounterClockwise : FrontFace.Clockwise
        Swag.require(plain.cullMode == .Back and plain.frontFace == .CounterClockwise)
        Swag.require(mirrored.cullMode == .Back and mirrored.frontFace == winding)
        Swag.require(twoSided.cullMode == .None and twoSided.frontFace == winding)
        Swag.require(twice.id == plain.id and (mirrored.id == plain.id) == dynamic)
        Swag.require(plain.dynamicFrontFace == dynamic and twoSided.dynamicFrontFace == dynamic)
        Swag.require(not draws[0].mirrored and not draws[1].mirrored and draws[2].mirrored and draws[3].mirrored)
    }
}

// A device with dynamic bias uses the shadow pass values even with baked front faces.
#test
{
    var scene = screenCube()
    scene.lights.add(Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Node{light: 0})
    scene.roots.add(1)
    var device: RecordingDevice
    device.featureSet.dynamicDepthBias = true
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let expectedBias = Vector2{2.25, 4.5}
    renderer.settings.shadows.depthBias = expectedBias.x
    renderer.settings.shadows.slopeBias = expectedBias.y
    render(ref device, ref renderer, ref scene)

    var biasedPipelines, biasedPasses: u32
    for ref pipeline in device.pipelines where pipeline.dynamicDepthBias
    {
        Swag.require(not pipeline.dynamicFrontFace and pipeline.depthBias == 0 and pipeline.slopeBias == 0)
        biasedPipelines += 1
    }

    for ref submission in device.submissions
    {
        for command in submission.commands where command.kind == .BeginDepthPass and command.dataSize == #sizeof(Vector2)
        {
            var bias: Vector2
            Memory.copy(ref bias, (unwrap submission.uniforms.buffer) + command.dataOffset, #sizeof(Vector2))
            Swag.require(bias == expectedBias)
            biasedPasses += 1
        }
    }

    Swag.require(biasedPipelines > 0 and biasedPasses > 0)
}

// Missing normals come from the faces, given normals are kept, and tangents are uploaded as the
// scene holds them: generated ones where asked, none otherwise.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))

    var given = triangle(NoMaterial)
    for _ in 3
    {
        given.normals.add(Vector3{0, 1, 0})
    }

    place(ref scene, #move given)

    // Image rows run down, so the first vertex sits at the bottom of the texture.
    var mapped = triangle(NoMaterial)
    let texCoords: [3] Vector2 = [{0, 1}, {1, 1}, {0, 0}]
    mapped.texCoordSets.resize(1)
    mapped.texCoordSets[0].add(texCoords)
    Swag.require(mapped.generateTangents())
    place(ref scene, #move mapped)

    // A face without area leaves an arbitrary up normal.
    var degenerate = triangle(NoMaterial)
    for ref position in degenerate.positions
    {
        deref position = {2, 2, 2}
    }

    place(ref scene, #move degenerate)

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    render(ref device, ref renderer, ref scene)

    // Draws are sorted by pipeline, and a primitive without normals has its own: take them back
    // in the order of their vertex buffers, which the upload created primitive by primitive.
    var draws = recordedDraws(device)
    Swag.require(draws.count == 4)
    draws.sort(func(x, y: RecordedDraw)->s32 => x.vertices < y.vertices ? -1 : x.vertices > y.vertices ? 1 : 0)

    // Read the attributes of vertex `index` of `draw` in its vertex buffer.
    func normal(device: RecordingDevice, draw: RecordedDraw, index: u64)->Vector3
    {
        return readVector3(device.contents[draw.vertices - 1].toSlice(), index * draw.stride + NormalOffset)
    }

    func tangent(device: RecordingDevice, draw: RecordedDraw, index: u64)->Vector4
    {
        return readVector4(device.contents[draw.vertices - 1].toSlice(), index * draw.stride + TangentOffset)
    }

    Swag.require(draws[0].stride == 48)
    for index in 3
    {
        requireVector(normal(device, draws[0], index), {0, 0, 1})
        Swag.require(tangent(device, draws[0], index).isEqualEpsilon({0, 0, 0, 0}))
        requireVector(normal(device, draws[1], index), {0, 1, 0})
        Swag.require(tangent(device, draws[2], index).isEqualEpsilon({1, 0, 0, 1}, Tolerance))
        requireVector(normal(device, draws[3], index), {0, 1, 0})
    }
}

// Uploading replaces the previous scene, releasing exactly what it created, and only the nodes
// the roots reach are drawn. The scene color target stays pooled between frames, and compiled
// pipelines stay cached.
#test
{
    var device: RecordingDevice
    var renderer = studioRenderer(ref device)

    // Measured frames would add a query pool per frame in flight.
    renderer.profiler().setEnabled(false)

    // The baker's four passes, three samplers and BRDF table; the output, resolve, background,
    // copy, downsampling and transmission refresh pipelines; two samplers; four studio environment
    // textures; an empty shadow atlas with its comparison and plain samplers; an LTC table and
    // sampler.
    Swag.require(device.liveCount() == 8 + 6 + 2 + 4 + 5)

    // The first frame bakes the studio environment; the following scene warms the renderer's
    // persistent pipelines and render targets before the resource lifecycle is measured.
    var empty: Scene
    render(ref device, ref renderer, ref empty)
    var warmup: Scene
    place(ref warmup, triangle(NoMaterial))
    render(ref device, ref renderer, ref warmup)
    renderer.release()
    let fixed = device.liveCount()

    var three: Scene
    for _ in 3
    {
        place(ref three, triangle(NoMaterial))
    }

    render(ref device, ref renderer, ref three)
    let threeResources = device.liveCount()
    Swag.require(threeResources > fixed)
    Swag.require(recordedDraws(device).count == 3)

    // A node that is no longer listed as a root is not drawn.
    three.roots.removeBack()
    render(ref device, ref renderer, ref three)
    Swag.require(device.liveCount() == threeResources)
    Swag.require(recordedDraws(device).count == 2)

    var one: Scene
    place(ref one, triangle(NoMaterial))
    render(ref device, ref renderer, ref one)
    Swag.require(device.liveCount() == threeResources - 4)

    renderer.release()
    Swag.require(device.liveCount() == fixed)
}

// A refused buffer in the second replacement primitive must retire all of the
// new allocations and leave the old draw intact until a retry succeeds.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = studioRenderer(gpu)
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    var scene = texturedSquare({magFilter: .Nearest})
    scene.images.add(Pixel.Image.create(4, 4, .RGBA8))
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    renderer.finishFrames()
    let old = recordedDraws(device)[0]
    let oldIndices = renderer.primitives[0].indices
    let map = unit(.BaseColor)
    let live = device.liveCount()

    var replacement = texturedSquares(2, {magFilter: .Linear})
    replacement.images.add(Pixel.Image.create(4, 4, .RGBA8))
    replacement.images.add(Pixel.Image.create(8, 8, .RGBA8))
    device.bufferQuota = 3
    requireError(try renderer.upload(ref replacement), message: "the recording device is out of buffers")
    Swag.require(device.bufferQuota == 0)
    Swag.check(device.liveCount() == live, "a rejected replacement changed the live resources")
    Swag.require(device.owns(old.vertices, .Buffer) and device.owns(oldIndices.id, .Buffer) and
                 device.owns(old.textures[map], .Texture) and device.owns(old.samplers[map], .Sampler),
                 "a refused replacement buffer discarded the active scene")

    device.bufferQuota = Swag.U32.Max
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let unchanged = recordedDraws(device)
    Swag.require(unchanged.count == 1 and unchanged[0].vertices == old.vertices and
                 unchanged[0].textures[map] == old.textures[map] and unchanged[0].samplers[map] == old.samplers[map])
    Swag.require(renderer.primitives[0].indices == oldIndices)

    expect renderer.upload(ref replacement)
    Swag.require(not device.owns(old.vertices, .Buffer) and not device.owns(oldIndices.id, .Buffer))
    world.extract(ref replacement)
    camera.fit(replacement.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let after = recordedDraws(device)
    Swag.require(after.count == 2 and after[0].textures[map] != after[1].textures[map])
}

// A rejected second material texture must leave the active geometry and bindings drawable.
// A retry installs the replacement and retires the previous scene.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = studioRenderer(gpu)
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    var scene = texturedSquare({magFilter: .Nearest})
    scene.images.add(Pixel.Image.create(4, 4, .RGBA8))
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    renderer.finishFrames()
    let before = recordedDraws(device)
    Swag.require(before.count == 1)
    let old = before[0]
    let map = unit(.BaseColor)
    let count = device.liveCount()
    let createdTextures = device.textures.count
    let createdSamplers = device.samplerIds.count

    var replacement = texturedSquares(2, {magFilter: .Linear})
    replacement.images.add(Pixel.Image.create(4, 4, .RGBA8))
    replacement.images.add(Pixel.Image.create(8, 8, .RGBA8))
    device.textureQuota = 1
    requireError(try renderer.upload(ref replacement), message: "the recording device is out of texture memory")
    Swag.require(device.textures.count == createdTextures + 1 and device.samplerIds.count == createdSamplers + 1)
    let abandonedTexture = device.textures.back().id
    let abandonedSampler = device.samplerIds.back()
    Swag.check(not device.owns(abandonedTexture, .Texture) and not device.owns(abandonedSampler, .Sampler))
    for entry in device.tables[cast(u32, DescriptorKind.Texture)]
    {
        Swag.check(entry.id != abandonedTexture, "a failed replacement kept an image descriptor")
    }

    for entry in device.tables[cast(u32, DescriptorKind.Sampler)]
    {
        Swag.check(entry.id != abandonedSampler, "a failed replacement kept a sampler descriptor")
    }

    Swag.check(device.liveCount() == count, "a failed replacement changed the live resources")
    Swag.require(device.owns(old.vertices, .Buffer) and device.owns(old.textures[map], .Texture) and
                 device.owns(old.samplers[map], .Sampler), "a failed replacement discarded the active scene")

    device.textureQuota = Swag.U64.Max
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let unchanged = recordedDraws(device)
    Swag.require(unchanged.count == 1 and unchanged[0].vertices == old.vertices and
                 unchanged[0].textures[map] == old.textures[map] and unchanged[0].samplers[map] == old.samplers[map])

    expect renderer.upload(ref replacement)
    Swag.require(not device.owns(old.vertices, .Buffer) and not device.owns(old.textures[map], .Texture) and
                 not device.owns(old.samplers[map], .Sampler))
    world.extract(ref replacement)
    camera.fit(replacement.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let after = recordedDraws(device)
    Swag.require(after.count == 2 and after[0].textures[map] != after[1].textures[map])
}

// A failed draw table growth preserves the live storage and retries the upload.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = studioRenderer(gpu)
    let target          = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let previous      = renderer.drawTable().buffer.buffer
    let previousCount = renderer.drawTable().buffer.count
    Swag.require(previous.isValid())

    discard world.add(0, Matrix4x4.createTranslation({0.125, 0, 0}))
    device.bufferQuota = 0
    requireError(try renderer.render(ref world, camera, target, {0, 0, 0, 1}), message: "the recording device is out of buffers")
    Swag.require(renderer.drawTable().buffer.buffer == previous and renderer.drawTable().buffer.count == previousCount)

    device.bufferQuota = Swag.U32.Max
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    // Growing the table may reserve up to a quarter more than the two records need.
    let needed = 2 * #sizeof(Shading.DrawConstants) / #sizeof(Vector4)
    Swag.require(renderer.drawTable().buffer.buffer.isValid())
    Swag.require(renderer.drawTable().buffer.count >= needed and renderer.drawTable().buffer.count <= needed + needed / 4)
}

// The exposure reaches the forward pass, which stores pre-exposed radiance, and the tone mapper
// and background reach the output pass.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.exposure   = Exposure.fromEv100(2)
    renderer.settings.toneMapper = .Aces
    render(ref device, ref renderer, ref scene)

    let exposure = readF32(forwardUniforms(device).toSlice(), #offsetof(Shading.FrameConstants.exposure))
    Swag.require(Math.abs(exposure - 1 / (1.2 * 4)) < Tolerance)
    Swag.require(Math.abs(Exposure.fromCamera(16, 1 / 100.0, 100).ev100() - Math.log2(cast(f32, 25600))) < 0.001)

    let output = device.submissions.back()
    let mapper = Math.make32(output.uniforms[19], output.uniforms[18], output.uniforms[17], output.uniforms[16])
    Swag.require(mapper == cast(u32, ToneMapper.Aces))
    Swag.require(device.targetDescs[output.commands[0].target.id - 1].format == .Rgba8)
}

// Opaque and masked surfaces lay depth in the prepass and shade at equal depth without writing
// it; masked ones resolve coverage from alpha in the prepass, with alpha to coverage when the
// scene color is multisampled. Blended surfaces shade after them in a pass of their own.
#test
{
    var scene: Scene
    scene.materials.add(Material{})
    scene.materials.add(Material{alphaMode: .Mask})
    scene.materials.add(Material{alphaMode: .Blend})
    place(ref scene, triangle(0))
    place(ref scene, triangle(1))
    place(ref scene, triangle(2))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    render(ref device, ref renderer, ref scene)

    // Prepass, forward, transparent, and output.
    let passes = device.framePasses()
    Swag.require(passes.count == 4)

    let depth = drawsOf(passes[0])
    Swag.require(depth.count == 2)
    let laid   = device.pipeline(depth[0].pipeline)
    let masked = device.pipeline(depth[1].pipeline)
    Swag.require(laid.depthCompare == .Less and
                 laid.depthWrite and
                 not laid.colorWrite and
                 not laid.alphaToCoverage)
    Swag.require(masked.depthCompare == .Less and
                 masked.depthWrite and
                 not masked.colorWrite and
                 masked.alphaToCoverage)
    Swag.require(variantOf(masked.fragment).key.alphaMode() == .Mask)

    let shaded = drawsOf(passes[1])
    Swag.require(shaded.count == 2)
    for draw in shaded
    {
        let pipeline = device.pipeline(draw.pipeline)
        Swag.require(pipeline.depthCompare == .Equal and
                     not pipeline.depthWrite and
                     pipeline.colorWrite and
                     pipeline.blend == .Opaque)
    }

    let blended = drawsOf(passes[2])
    Swag.require(blended.count == 1)
    let over = device.pipeline(blended[0].pipeline)
    Swag.require(over.blend == .Alpha and over.depthTest and not over.depthWrite)
    Swag.require(variantOf(over.fragment).key.alphaMode() == .Blend)

    // Without multisampling, a mask discards below the cutoff instead.
    renderer.settings.samples = 1
    render(ref device, ref renderer, ref scene)
    let single = drawsOf(device.framePasses()[0])
    Swag.require(single.count == 2 and not device.pipeline(single[1].pipeline).alphaToCoverage)
}

// Returns the target `pass` draws into.
func passTarget(pass: RecordedSubmission)->TargetHandle
{
    for command in pass.commands where command.kind == .BeginPass
    {
        return command.target
    }

    Swag.require(false, "the pass draws into no target")
    return {}
}

// A multisampled scene color resolves with the renderer's tone-mapped resolve: the target the
// forward pass draws into names it, it reads the samples through the texture table entry its
// push constants name and writes one sample, and the output pass reads that target through the
// texture table. A single-sampled scene color names no resolve.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    render(ref device, ref renderer, ref scene)

    let passes  = device.framePasses()
    let forward = passTarget(passes[1])
    let desc    = device.targetDescs[forward.id - 1]
    Swag.require(desc.samples == 4 and desc.format == .Rgba16Float and desc.sampled)
    Swag.require(desc.resolve.id == renderer.resolvePipeline.id)

    let resolve = device.pipeline(renderer.resolvePipeline.id)
    Swag.require(not resolve.compute and not resolve.depthTest and resolve.blend == .Opaque)
    Swag.require(resolve.attachments.color == .Rgba16Float and
                 resolve.attachments.samples == 1 and
                 not resolve.attachments.depth)
    Swag.require(resolve.fragment.startsWith("//@swag resolveScene\n"))

    var read   = false
    let output = passes.back()
    for command in output.commands where command.kind == .SetPushConstants and command.dataSize == #sizeof(Shading.TonemapPush)
    {
        var constants: Shading.TonemapPush
        Memory.copy(ref constants, (unwrap output.uniforms.buffer) + command.dataOffset, #sizeof(Shading.TonemapPush))
        let entry = device.tables[cast(u32, DescriptorKind.Texture)][constants.source]
        read = entry.target and entry.id == forward.id
    }

    Swag.require(read)

    renderer.settings.samples = 1
    render(ref device, ref renderer, ref scene)
    let single = device.targetDescs[passTarget(device.framePasses()[1]).id - 1]
    Swag.require(single.samples == 1 and not single.resolve.isValid())
}

// Blended surfaces draw from the farthest to the nearest.
#test
{
    var scene: Scene
    scene.materials.add(Material{alphaMode: .Blend})
    place(ref scene, triangle(0))
    place(ref scene, triangle(0))
    scene.nodes[0].translation = {0, 0, 1}
    scene.nodes[1].translation = {0, 0, -1}

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    render(ref device, ref renderer, ref scene)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let eye = camera.position()
    let firstFarther = (eye - Vector3{0, 0, 1}).length() > (eye - Vector3{0, 0, -1}).length()

    let draws = drawsOf(device.framePasses()[2])
    Swag.require(draws.count == 2)
    Swag.require((draws[0].vertices < draws[1].vertices) == firstFarther)
}

// Sorting opaque, blended and shadow draws as separate jobs keeps the order of every list.
#[Swag.TestTag("stress")]
#test
{
    var scene: Scene
    scene.materials.add(Material{})
    scene.materials.add(Material{alphaMode: .Blend})
    place(ref scene, triangle(0))
    place(ref scene, triangle(1))
    for index in 8192
    {
        let depth = cast(f32, 8192 - index) / 8192
        scene.nodes.add(Node{mesh: cast(u32, index & 1), translation: {0, 0, depth}})
        scene.roots.add(cast(u32, scene.nodes.count - 1))
    }

    scene.lights.add(Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 4)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))

    var device: RecordingDevice
    var renderer = studioRenderer(ref device)
    render(ref device, ref renderer, ref scene)

    func requireSorted(keys: [..] const u64)
    {
        for i in 1 until keys.count
        {
            Swag.require(keys[i - 1] <= keys[i])
        }
    }

    // The lists as the passes recorded them, held by the frame's slot.
    let draws = ref renderer.recordedDraws
    Swag.require(draws.keys.count == 4097 and draws.transparentKeys.count == 4097)
    requireSorted(draws.keys)
    requireSorted(draws.transparentKeys)

    var casters = 0_u64
    let held    = ref renderer.frameSlots[renderer.frameSlot]
    for index in renderer.shadows.viewCount
    {
        let keys = held.shadowKeys[index * 3].toSlice()
        requireSorted(keys)
        casters += keys.count
    }

    Swag.require(casters > 0)
}

// Counts the commands of `kind` in `commands`.
func countOf(commands: Array!{Command}, kind: CommandKind)->u32
{
    var result = 0_u32
    for command in commands where command.kind == kind
    {
        result += 1
    }

    return result
}

// A transmissive surface reads the opaque scene behind it: a copy pass fills a mip-chained
// texture from the scene color after the opaque passes, and the transparent pass reads it.
// One aligned tile can write three levels in one dispatch. Devices without storage textures
// use blits instead.
#test
{
    var scene: Scene
    scene.materials.add(Material{})
    scene.materials.add(Material{metallic: 0, transmission: 1})
    place(ref scene, triangle(0))
    place(ref scene, triangle(1))
    scene.nodes[0].translation = {0, 0, -1}

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    render(ref device, ref renderer, ref scene)

    // Prepass, forward, copy, transparent, and output.
    let passes = device.framePasses()
    Swag.require(passes.count == 5)
    Swag.require(drawsOf(passes[0]).count == 1 and drawsOf(passes[1]).count == 1)

    // The 8 by 8 copy has three levels below the first.
    let copy = passes[2].commands
    Swag.require(copy[0].kind == .BeginTexturePass and device.texture(copy[0].texture.id).mipmaps)
    Swag.require(countOf(copy, .Dispatch) == 1 and countOf(copy, .GenerateMipmaps) == 0)
    var levels: Shading.DownsamplePush
    for command in copy where command.kind == .SetPushConstants and command.dataSize == #sizeof(Shading.DownsamplePush)
    {
        Memory.copy(ref levels, (unwrap passes[2].uniforms.buffer) + command.dataOffset, #sizeof(Shading.DownsamplePush))
    }

    Swag.require(levels.second.exists() and levels.third.exists() and levels.second != levels.third)

    // The frame record of the transparent pass names the copy and a sampler in the tables.
    var record: Shading.FrameConstants
    let recordBytes = device.frameRecordOf(passes[3])
    Memory.copy(ref record, unwrap recordBytes.buffer, #sizeof(Shading.FrameConstants))
    let source = device.tables[cast(u32, DescriptorKind.Texture)][record.transmissionSource[0]]
    let bound  = source.id == copy[0].texture.id and record.transmissionSource[1] != 0

    let refracted = drawsOf(passes[3])
    Swag.require(bound and refracted.count == 1)
    Swag.require(variantOf(device.pipeline(refracted[0].pipeline).fragment).key.features() & .Transmission)

    // Without a transmissive surface, no copy is made.
    scene.materials[1].transmission = 0
    render(ref device, ref renderer, ref scene)
    Swag.require(device.framePasses().count == 3)

    scene.materials[1].transmission = 1
    var blitting: RecordingDevice
    blitting.featureSet.storageTextures = false
    var blitted = expect Renderer.create(ref blitting, {quality: .Reference})
    render(ref blitting, ref blitted, ref scene)
    let blits = blitting.framePasses()[2].commands
    Swag.require(countOf(blits, .Dispatch) == 0 and countOf(blits, .GenerateMipmaps) == 1)
}

// Pipelines compile once per shader key: materials that differ only in their factors share one,
// a layer the shader evaluates gets its own, and later frames compile nothing.
#test
{
    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 0, 0, 1}, roughness: 0.2})
    scene.materials.add(Material{baseColor: {0, 1, 0, 1}, roughness: 0.8})
    scene.materials.add(Material{clearcoat: {factor: 1}})
    place(ref scene, triangle(0))
    place(ref scene, triangle(1))
    place(ref scene, triangle(2))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    render(ref device, ref renderer, ref scene)

    // The second frame takes the second frame slot, with its own timestamp queries.
    render(ref device, ref renderer, ref scene)
    let created = device.liveCount()

    let draws = recordedDraws(device)
    Swag.require(draws.count == 3)
    let plain  = device.pipeline(draws[0].pipeline)
    let coated = device.pipeline(draws[2].pipeline)
    Swag.require(draws[1].pipeline == plain.id and coated.id != plain.id)
    Swag.require(variantOf(coated.fragment).key.features() & .Clearcoat)
    Swag.require(not (variantOf(plain.fragment).key.features() & .Clearcoat))

    render(ref device, ref renderer, ref scene)
    Swag.require(device.liveCount() == created)

    // Toggling shadow maps selects a shader per view, even after the pipelines are cached.
    Swag.require(not variantOf(plain.fragment).options.has(Shading.SurfaceOptions.NoShadowMaps))
    renderer.settings.shadows.enabled = false
    render(ref device, ref renderer, ref scene)
    let unshadowed = device.pipeline(recordedDraws(device)[0].pipeline)
    Swag.require(variantOf(unshadowed.fragment).options.has(Shading.SurfaceOptions.NoShadowMaps))

    renderer.settings.shadows.enabled = true
    render(ref device, ref renderer, ref scene)
    Swag.require(recordedDraws(device)[0].pipeline == plain.id)
}

// A change of light shape or shadow setting selects the matching forward pipeline for the view.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))
    scene.lights.add(Light{kind: .Point})
    scene.nodes.add(Node{light: 0})
    scene.roots.add(cast(u32, scene.nodes.count - 1))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    renderer.settings.shadows.enabled  = false

    const PointsOnly = Shading.SurfaceOptions.PointsOnly
    render(ref device, ref renderer, ref scene)
    let pointPipeline = recordedDraws(device)[0].pipeline
    Swag.require(variantOf(device.pipeline(pointPipeline).fragment).options.has(PointsOnly))

    scene.lights[0].kind = .Spot
    render(ref device, ref renderer, ref scene)
    Swag.require(not variantOf(device.pipeline(recordedDraws(device)[0].pipeline).fragment).options.has(PointsOnly))

    scene.lights[0] = Light{kind: .Point, radius: 0.1}
    render(ref device, ref renderer, ref scene)
    Swag.require(not variantOf(device.pipeline(recordedDraws(device)[0].pipeline).fragment).options.has(PointsOnly))

    scene.lights[0].radius = 0
    renderer.settings.shadows.enabled = true
    render(ref device, ref renderer, ref scene)
    Swag.require(not variantOf(device.pipeline(recordedDraws(device)[0].pipeline).fragment).options.has(PointsOnly))

    renderer.settings.shadows.enabled = false
    render(ref device, ref renderer, ref scene)
    Swag.require(recordedDraws(device)[0].pipeline == pointPipeline)
}

// With the solar sky disabled, the first frame without an environment bakes the studio once;
// a renderer whose caller set an environment before its first frame never bakes the studio.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))

    var device: RecordingDevice
    var studio = expect Renderer.create(ref device, {quality: .Reference})
    studio.settings.solarSky.enabled = false
    Swag.require(studio.environment == null and studio.environments.count == 0)
    render(ref device, ref studio, ref scene)
    Swag.require(studio.environments.count == 1 and studio.environment == studio.environments[0].environment)
    render(ref device, ref studio, ref scene)
    Swag.require(studio.environments.count == 1)

    var lit = expect Renderer.create(ref device, {quality: .Reference})
    lit.settings.solarSky.enabled = false
    expect lit.setEnvironment(Pixel.Image.create(8, 4, .RGBF32), {cubeSize: 16, specularSize: 16, sheenSize: 16})
    let set = lit.environment
    render(ref device, ref lit, ref scene)
    Swag.require(lit.environments.count == 1 and lit.environment == set)
}

// Cooked results are kept under the directory the options name, under the temporary directory
// by default, and nowhere when cooking is off; a test run keeps none by default.
#test
{
    Swag.require(Renderer.cookDirectory({}).isEmpty())
    Swag.require(Renderer.cookDirectory({directory: "cooked"}) == "cooked")
    Swag.require(Renderer.cookDirectory({directory: "cooked", enabled: false}).isEmpty())
    Swag.require(Renderer.openCookCache({}) == null)
}

// Returns a cube standing on a floor, which the default settings light with the sun of the solar
// sky and its shadows, so that a frame runs every job of its preparation.
func shadowedScene()->Scene
{
    var result = screenCube()
    var floor: Primitive
    addQuad(ref floor, {-4, -0.5, 4}, {8, 0, 0}, {0, 0, -8})
    var mesh: Mesh
    mesh.primitives.add(#move floor)
    result.meshes.add(#move mesh)
    result.nodes.add(Node{mesh: 1})
    result.roots.add(1)
    return result
}

// The thread that ran a job of a frame.
struct JobThread
{
    name:   String
    thread: u64
}

// Renders three frames of `scene` from an orbiting camera on a new recording device, with the
// device jobs on `deviceThread` when one is given, and returns what the device recorded with the
// thread of each job of the last frame measured.
func renderFrames(scene: *const Scene, deviceThread: maybe *Swag.Executor, device: *RecordingDevice, jobs: *Array!{JobThread})
{
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = deviceThread
    renderer.profiler().setEnabled(true)
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        camera.yaw += Angle.fromDegrees(10)
    }

    // The names of the jobs live as long as the renderer.
    for job in renderer.frameStats().jobs
    {
        jobs.add(JobThread{job.name, job.thread})
    }
}

// A renderer given a device thread draws the same frames as one that draws on the thread that
// renders. Its device jobs, the preparation of the view and its passes included, run on the
// device thread as jobs of the frame's graph, and its jobs that do not use the device stay on the
// thread that renders.
#test
{
    let scene = shadowedScene()
    var direct, pinned:         RecordingDevice
    var directJobs, pinnedJobs: Array!{JobThread}
    renderFrames(ref scene, null, ref direct, ref directJobs)

    var device:   u64
    var probe:    Swag.Work
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    probe.submit(func|ref device|() { device = Env.Process.currentThreadId() }, executor: ref executor)
    probe.wait()
    renderFrames(ref scene, ref executor, ref pinned, ref pinnedJobs)

    // Resources the device jobs create first may take their handles in another order, as they
    // may from one run to the next: compare what the frames record, not the handles.
    Swag.require(pinned.submissions.count == direct.submissions.count)
    Swag.require(pinned.bufferWrites.count == direct.bufferWrites.count)
    for submission, index in pinned.submissions
    {
        let expected = ref direct.submissions[index]
        Swag.require(submission.commands.count == expected.commands.count and submission.barriers.count == expected.barriers.count)
        Swag.require(submission.uniforms.count == expected.uniforms.count and submission.queue == expected.queue)
    }

    let draws    = drawsOf(pinned.lastPassInto(.Rgba16Float))
    let expected = drawsOf(direct.lastPassInto(.Rgba16Float))
    Swag.require(draws.count != 0 and draws.count == expected.count)
    for draw, index in draws
    {
        Swag.require(draw.indexCount == expected[index].indexCount and draw.constants.draw == expected[index].constants.draw)
    }

    // The device jobs, those the draw spawned included, ran on the device thread, and the
    // culling of the camera on the thread that renders.
    func threadOf(jobs: Array!{JobThread}, name: string)->u64
    {
        for job in jobs where job.name == name
        {
            return job.thread
        }

        Swag.require(false, name)
        return 0
    }

    const DeviceJobs: [7] string = ["draw table upload", "prepare draws", "plan shadows", "light upload", "traced scene", "declare passes", "submit"]
    let caller = Env.Process.currentThreadId()
    for name in DeviceJobs
    {
        Swag.require(threadOf(pinnedJobs, name) == device, name)
    }

    Swag.require(threadOf(pinnedJobs, "cull") == caller)
    for job in directJobs where job.name == "prepare draws" or job.name == "declare passes"
    {
        Swag.require(job.thread == caller)
    }
}

// While the device thread still finishes the work of a previous frame, the thread that renders
// already runs the jobs of the next frame that do not use the device: here the job that brings
// the world up to date, which the device thread waits for before it moves on.
#test
{
    let scene = shadowedScene()
    var device: RecordingDevice
    let gpu:    IDevice = ref device

    var prepared: Swag.AtomicFlag
    var overlapped = false
    var previous: Swag.Work
    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    // The device thread is busy with the previous frame until the next one has begun.
    previous.submit(func|ref prepared, ref overlapped|()
    {
        Threading.waitUntil("the next frame is prepared", func|prepared = ref prepared|()->bool => prepared.isRaised())
        overlapped = true
    },
                    executor: ref executor)

    let prepare = func|ref prepared|(_: Threading.TaskJob) fail { discard prepared.raise() }
    expect renderer.renderPrepared(ref world, prepare, {camera: camera, target: target, settings: renderer.settings, background: {0, 0, 0, 1}})
    previous.wait()
    Swag.require(overlapped)
    Swag.require(drawsOf(device.lastPassInto(.Rgba16Float)).count != 0)
}

// A frame given a completion goes on once the jobs of the thread that renders have run: the next
// frame brings its world up to date while the device thread has not yet recorded the frame before,
// then completes that frame before its own device jobs start. Each frame draws the world of its
// slot, relayed from the same world, and the frames draw what frames drawn one after the other do.
#test
{
    let scene = shadowedScene()
    var direct, device: RecordingDevice
    var directJobs:     Array!{JobThread}
    renderFrames(ref scene, null, ref direct, ref directJobs)

    var prepared:    Swag.AtomicFlag
    var held        = false
    var blocking:    Swag.Work
    var unsubmitted = false
    var completions: Array!{u32}
    var failures    = 0
    var executor:    Swag.Executor
    executor.start()
    defer executor.close()

    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    renderer.profiler().setEnabled(true)
    expect renderer.upload(ref scene)
    var source: RenderWorld
    source.extract(ref scene)
    var relays: [2] WorldHandoff
    var worlds: [2] RenderWorld
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    // The device thread starts the device jobs of the first frame once the second frame has
    // brought its world up to date.
    blocking.submit(func|ref prepared, ref held|()
    {
        Threading.waitUntil("the next frame is prepared", func|prepared = ref prepared|()->bool => prepared.isRaised())
        held = true
    },
                    executor: ref executor)

    let submitted = device.submissions.count
    for frame in 3_u32
    {
        let index   = cast(u32, frame)
        let slot    = index % 2
        let prepare = func|ref relays, ref worlds, ref source, ref prepared, ref device, ref unsubmitted, index, slot, submitted|(_: Threading.TaskJob) fail
        {
            Swag.require(relays[slot].publish(ref source))
            discard relays[slot].receive(ref worlds[slot])
            if index == 1
            {
                unsubmitted = device.submissions.count == submitted
                discard prepared.raise()
            }
        }

        let completed: func||(maybe any) = func|ref completions, ref failures, index|(failure: maybe any)
        {
            completions.add(index)
            if failure
            {
                failures += 1
            }
        }

        expect renderer.renderPrepared(ref worlds[slot], prepare, {camera: camera, target: target, settings: renderer.settings, background: {0, 0, 0, 1}}, completed)

        // A frame completes the frame before, and goes on.
        Swag.require(completions.count == frame and renderer.hasFrameInFlight())
        camera.yaw += Angle.fromDegrees(10)
    }

    renderer.finishFrames()
    blocking.wait()
    Swag.require(held and unsubmitted)
    Swag.require(completions.count == 3 and completions[0] == 0 and completions[1] == 1 and completions[2] == 2)
    Swag.require(failures == 0 and not renderer.hasFrameInFlight())
    Swag.require(worlds[0].changeOrigin == source.changeOrigin and worlds[1].changeOrigin == source.changeOrigin)

    Swag.require(device.submissions.count == direct.submissions.count)
    let draws    = drawsOf(device.lastPassInto(.Rgba16Float))
    let expected = drawsOf(direct.lastPassInto(.Rgba16Float))
    Swag.require(draws.count != 0 and draws.count == expected.count)
    for draw, index in draws
    {
        Swag.require(draw.indexCount == expected[index].indexCount and draw.constants.draw == expected[index].constants.draw)
    }
}

struct FrameHandoverLossOverlay
{
    nextPrepared: *const Swag.AtomicFlag
}

impl IRenderOverlay for FrameHandoverLossOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, _: *OverlayGraph) fail
    {
        let ready = .nextPrepared
        Threading.waitUntil("the successor prepares before the first frame fails", func|ready|()->bool
                            => ready.isRaised())
        try Gpu.Vulkan.check(.VK_ERROR_DEVICE_LOST, "injected loss before handover")
    }

    mtd impl release(_: IDevice) {}
}

// A device loss completes the first frame and fails its already prepared successor before drawing.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var prepared: Swag.AtomicFlag
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var first, next: RenderWorld
    var overlay = FrameHandoverLossOverlay{ref prepared}
    let overlays: [1] IRenderOverlay = [ref overlay]
    let request = RenderView{target: target, settings: renderer.settings, overlays: overlays}

    var completions: Array!{bool}
    var accepted: u64
    let firstDone = func|ref completions, ref accepted, ref device|(failure: maybe any)
    {
        completions.add(failure and Gpu.isDeviceLoss(failure))
        accepted = device.submissions.count
    }
    let nextDone = func|ref completions|(failure: maybe any)
    {
        completions.add(failure and Gpu.isDeviceLoss(failure))
    }
    expect renderer.renderPrepared(ref first, func||(_: Threading.TaskJob) fail {}, request, onComplete: firstDone)
    Swag.require(renderer.hasFrameInFlight() and completions.isEmpty())

    let prepareNext = func|ref prepared|(_: Threading.TaskJob) fail { discard prepared.raise() }
    expect renderer.renderPrepared(ref next, prepareNext, {target: target, settings: renderer.settings}, onComplete: nextDone)
    renderer.finishFrames()
    Swag.require(completions.count == 2 and completions[0] and completions[1])
    Swag.require(device.submissions.count == accepted and not renderer.hasFrameInFlight())
}

// An overlay whose draw, in the frame it holds, waits while it records until the preparation of
// the next frame has placed that frame's camera, and remembers whether it saw it.
struct HoldingOverlay
{
    renderer:   *const Renderer
    eye:        Vector3     // The eye of the frame after the one held.
    hold:       u32         // One more than the index of the frame held.
    declared:   u32
    overlapped: bool
}

impl IRenderOverlay for HoldingOverlay
{
    mtd impl declare(_: IDevice, _: *const OverlayContext, graph: *OverlayGraph) fail
    {
        .declared += 1
        if .declared == .hold
        {
            discard graph.addDraw("hold", me)
        }
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for HoldingOverlay
{
    mtd impl record(_: *CommandList)
    {
        let source = me
        Threading.waitUntil("the next frame moves the eye", func|source|()->bool => (source.renderer.lodEye - source.eye).length() <= 1e-4)
        .overlapped = true
    }
}

// Returns the buffers of the draw tables, or of the material tables, the draws of `submissions`
// read, in order, each run of draws reading the same table once.
func tablesOf(device: RecordingDevice, submissions: [..] const RecordedSubmission, materials: bool)->Array!{u64}
{
    var result: #returntype
    for submission in submissions
    {
        for draw in drawsOf(submission)
        {
            let table = entryId(device, .Buffer, materials ? draw.constants.materialTable : draw.constants.drawTable)
            if result.isEmpty() or result.back() != table
            {
                result.add(table)
            }
        }
    }

    return result
}

// While the passes of a frame record, the next frame with the same settings prepares its draws,
// lights and shadows and writes its own draw table: the passes read the lists and the table of
// their frame, held apart from those the next frame writes, and the frames draw what frames drawn
// one after the other draw.
#test
{
    let scene = shadowedScene()
    var direct:     RecordingDevice
    var directJobs: Array!{JobThread}
    renderFrames(ref scene, null, ref direct, ref directJobs)

    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)

    var cameras: [3] OrbitCamera
    cameras[0].fit(scene.bounds())
    for index in 1 until 3
    {
        cameras[index]     = cameras[index - 1]
        cameras[index].yaw += Angle.fromDegrees(10)
    }

    // The passes of frame one wait for the preparation of frame two.
    var overlay                       = HoldingOverlay{renderer: ref renderer, eye: cameras[2].position(), hold: 2}
    let overlays:  [1] IRenderOverlay = [ref overlay]
    let first                         = device.submissions.count
    let prepare                       = func(_: Threading.TaskJob) fail {}
    let completed: func||(maybe any)     = func(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) }
    for frame in 3
    {
        expect renderer.renderPrepared(ref world,
                                       prepare,
                                       {camera: cameras[frame], target: target, settings: renderer.settings,
                                        background: {0, 0, 0, 1}, overlays: overlays},
                                       completed)
    }

    renderer.finishFrames()
    Swag.require(overlay.overlapped)
    Swag.require(renderer.frameSlots[0].early and renderer.frameSlots[1].early)

    // Each frame drew from the draw table it wrote, the two frames in flight from different ones.
    let tables = renderer.drawTables[0].buffer.buffer.id
    let other  = renderer.drawTables[1].buffer.buffer.id
    Swag.require(tables != 0 and other != 0 and tables != other)
    let frames = tablesOf(device, device.submissions.toSlice()[first until device.submissions.count], false)
    Swag.require(frames.count == 3 and frames[0] == tables and frames[1] == other and frames[2] == tables)

    // So did they from the material table of their slot.
    let materials      = renderer.materialBuffers[0].buffer.id
    let otherMaterials = renderer.materialBuffers[1].buffer.id
    Swag.require(materials != 0 and otherMaterials != 0 and materials != otherMaterials)
    let read = tablesOf(device, device.submissions.toSlice()[first until device.submissions.count], true)
    Swag.require(read.count == 3 and read[0] == materials and read[1] == otherMaterials and read[2] == materials)

    // The lists the passes of the last two frames recorded are held by their slots.
    Swag.require(renderer.frameSlots[0].keys.toSlice().buffer != renderer.frameSlots[1].keys.toSlice().buffer)

    let draws    = drawsOf(device.lastPassInto(.Rgba16Float))
    let expected = drawsOf(direct.lastPassInto(.Rgba16Float))
    Swag.require(draws.count != 0 and draws.count == expected.count)
    for draw, index in draws
    {
        Swag.require(draw.indexCount == expected[index].indexCount and draw.constants.draw == expected[index].constants.draw)
    }
}

// A frame whose settings differ from the frame before's prepares once that frame has completed,
// into the draw table the frame before wrote.
#test
{
    let scene = shadowedScene()
    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let prepare  = func(_: Threading.TaskJob) fail {}
    var settings = renderer.settings
    for frame in 2
    {
        settings.exposure.scale = frame ? 0.5 : 1
        expect renderer.renderPrepared(ref world, prepare, {camera: camera, target: target, settings: settings, background: {0, 0, 0, 1}}, func(_: maybe any) {})
    }

    renderer.finishFrames()
    let last = ref renderer.frameSlots[renderer.frameSlot]
    Swag.require(not last.early and last.table == 0 and renderer.drawTableSlot == 0)
    Swag.require(not renderer.drawTables[1].buffer.buffer.isValid() and not renderer.materialBuffers[1].buffer.isValid())
}

// Returns the buffers of the joint matrices, then of the previous frame's, that the deformed
// draws of `submissions` read, in order, each run of draws reading the same arrays once.
func deformationsOf(device: RecordingDevice, submissions: [..] const RecordedSubmission)->Array!{struct {frame: u64, previous: u64}}
{
    var result: #returntype
    for submission in submissions
    {
        for command in submission.commands where command.kind == .SetPushConstants and command.dataSize == #sizeof(Shading.DeformedPush)
        {
            var constants: Shading.DeformedPush
            Memory.copy(ref constants, (unwrap submission.uniforms.buffer) + command.dataOffset, #sizeof(Shading.DeformedPush))
            let frame    = entryId(device, .Buffer, constants.buffers[0])
            let previous = entryId(device, .Buffer, constants.buffers[2])
            if result.isEmpty() or result.back().frame != frame or result.back().previous != previous
            {
                result.add({frame, previous})
            }
        }
    }

    return result
}

// While the passes of an animated frame record, the next frame uploads its joint matrices into an
// array that frame reads neither as its own nor as its previous: overlapping frames use three
// arrays, each frame reading as its previous the one the frame before drew with, where frames
// drawn one after the other use two.
#test
{
    let scene = expect Scene.load(testFixturePath("skin-eight-influences-animated.gltf"))
    let rig   = AnimationRig.create(ref scene)
    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    renderer.settings.solarSky.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.players.add(AnimationPlayer{clip: 0, time: 0.5})
    instance.attach(ref world)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)

    var cameras: [3] OrbitCamera
    cameras[0].fit(world.bounds())
    for index in 1 until 3
    {
        cameras[index]     = cameras[index - 1]
        cameras[index].yaw += Angle.fromDegrees(10)
    }

    // The passes of frame one wait for the preparation of frame two.
    var overlay                       = HoldingOverlay{renderer: ref renderer, eye: cameras[2].position(), hold: 2}
    let overlays:  [1] IRenderOverlay = [ref overlay]
    let first                         = device.submissions.count
    let prepare                       = func(_: Threading.TaskJob) fail {}
    let completed: func||(maybe any)     = func(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) }
    for frame in 3
    {
        expect renderer.renderPrepared(ref world,
                                       prepare,
                                       {camera: cameras[frame], target: target, settings: renderer.settings,
                                        background: {0, 0, 0, 1}, overlays: overlays},
                                       completed)
    }

    renderer.finishFrames()
    Swag.require(overlay.overlapped)
    Swag.require(renderer.frameSlots[0].early and renderer.frameSlots[1].early)

    var arrays: [3] u64
    for array, index in renderer.deformation.arrays
    {
        arrays[index] = array.elements.buffer.id
        Swag.require(arrays[index] != 0)
    }

    let frames = deformationsOf(device, device.submissions.toSlice()[first until device.submissions.count])
    Swag.require(frames.count == 3)
    Swag.require(frames[0].frame == arrays[1] and frames[1].frame == arrays[2] and frames[2].frame == arrays[0])
    Swag.require(frames[1].previous == frames[0].frame and frames[2].previous == frames[1].frame)

    // Frames drawn one after the other alternate between two arrays.
    let start = device.submissions.count
    for frame in 2
    {
        expect renderer.render(ref world, cameras[frame], target, {0, 0, 0, 1})
    }

    let sequential = deformationsOf(device, device.submissions.toSlice()[start until device.submissions.count])
    Swag.require(sequential.count == 2 and sequential[0].frame == arrays[2] and sequential[1].frame == arrays[0])
    Swag.require(sequential[0].previous == frames[2].frame and sequential[1].previous == sequential[0].frame)
}

// A frame that goes on while the next one prepares bakes the studio environment of a renderer
// that has none, without the sun, from its own jobs, which wait for no frame.
#test
{
    let scene = shadowedScene()
    var executor: Swag.Executor
    executor.start()
    defer executor.close()

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    renderer.settings.solarSky.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    let prepare = func(_: Threading.TaskJob) fail {}
    let completed: func||(maybe any) = func(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) }
    for _ in 2
    {
        expect renderer.renderPrepared(ref world, prepare, {camera: camera, target: target, settings: renderer.settings, background: {0, 0, 0, 1}}, completed)
    }

    renderer.finishFrames()
    Swag.require(renderer.environment != null and renderer.frameEnvironment == renderer.environment)
}

// A frame read back without waiting leaves the GPU running it while the next frame records: the
// copy of frame one is still incomplete when frame two has been recorded and submitted, and
// reading it then waits for it. Each frame slot reads back the copy of its own frame.
#test
{
    let scene = shadowedScene()
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var readback: TargetReadback
    defer readback.release(gpu)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let first = expect readback.begin(gpu, target)

    let recorded = device.submissions.count
    camera.yaw += Angle.fromDegrees(10)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(device.submissions.count > recorded)
    Swag.require(readback.isPending(first) and not expect readback.isReady(gpu, first))
    let second = expect readback.begin(gpu, target)
    Swag.require(second != first)

    // The copies follow the work of their frames, the second after the passes of frame two.
    let copies = ref device.targetCopies
    Swag.require(copies.count == 2 and
                 copies[0].submissions == recorded and
                 copies[1].submissions == device.submissions.count)
    Swag.require(copies[0].buffer != copies[1].buffer)

    let waited = device.waited
    device.queueDone[0] = copies[0].ticket.value
    Swag.require(expect readback.isReady(gpu, first))
    let image = expect readback.read(gpu, first)
    Swag.require(device.waited == waited)
    Swag.require(image.width == 32 and image.height == 24)
    Swag.require(image.pixels[0] == cast(u8, copies[0].ticket.value) and image.pixels.back() == cast(u8, copies[0].ticket.value))
    Swag.require(not readback.isPending(first) and readback.isPending(second))

    device.queueDone[0] = copies[1].ticket.value
    let next = expect readback.read(gpu, second)
    Swag.require(next.pixels[0] == cast(u8, copies[1].ticket.value))
}

// Readback polling uses the device's error-reporting service when it is available.
#test
{
    let owner = expect Gpu.CpuDevice.open()
    defer Gpu.CpuDevice.close(owner)
    let other = expect Gpu.CpuDevice.open()
    defer Gpu.CpuDevice.close(other)
    let issued: IDevice = owner
    let foreign: IDevice = other

    let ticket = expect issued.submit({lists: []})
    var readback: TargetReadback
    readback.slots[0] = {ticket: ticket, pending: true}
    Swag.require(expect readback.isReady(issued, 0))
    requireError(try readback.isReady(foreign, 0), Errors.BadParameterError)
    Swag.require(readback.isPending(0))
}

// Pending copies cannot replace a displayed frame. A completed prefix publishes its newest pose.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu: IDevice = ref device
    let target       = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var output: ViewOutput
    let published = ref output.published
    defer published.readback.release(gpu)
    var view:     View
    var profiler: FrameProfiler
    view.ready.init()
    view.wake.init()

    var requested: [3] u64
    for index in 2
    {
        requested[index] = Time.monotonicTicks()
        published.reserveReadback()
        published.current.request.serial      = index + 1
        published.current.request.requestedAt = requested[index]
        published.startReadback(ref view, gpu, target)
    }

    Swag.require(not published.hasReadbackRoom())
    view.requested = true
    published.publishReady(ref view, gpu, ref profiler)
    let pending = view.status()
    Swag.require(pending.completedFrame == 0 and pending.completedTiming.publishedAt == 0)
    Swag.require(not pending.skippedReadbacks and not pending.lastSkippedReadbackFrame)
    Swag.require(not published.hasReadbackRoom() and device.waited == 0)

    device.queueDone[0] = device.targetCopies[0].ticket.value
    published.publishReady(ref view, gpu, ref profiler)
    var serial: u64
    let first = view.takeFrame(ref serial)
    Swag.require(serial == 1 and first.pixels[0] == cast(u8, device.targetCopies[0].ticket.value))
    let firstTiming = view.status().completedTiming
    Swag.require(firstTiming.requestedAt == requested[0] and firstTiming.publishedAt >= requested[0])
    view.setPresentedFrame(serial)
    Swag.require(published.hasReadbackRoom())
    Swag.require(expect view.wake.waitFor(0_ms))

    requested[2] = Time.monotonicTicks()
    published.reserveReadback()
    published.current.request.serial         = 3
    published.current.request.requestedAt    = requested[2]
    published.current.request.simulationTick = {value: 23, known: true}
    published.startReadback(ref view, gpu, target)
    published.publishReady(ref view, gpu, ref profiler)
    Swag.require(view.status().completedFrame == 1 and view.takeFrame().width == 0)

    device.queueDone[0] = device.targetCopies[2].ticket.value
    published.publishReady(ref view, gpu, ref profiler)
    var tick: SimulationTick
    let newest = view.takeFrame(ref serial, simulationTick: ref tick)
    Swag.require(serial == 3 and newest.pixels[0] == cast(u8, device.targetCopies[2].ticket.value))
    Swag.require(tick.known and tick.value == 23)
    Swag.require(view.takeFrame(simulationTick: ref tick).width == 0 and not tick.known)
    Swag.require(published.recent[published.latest].request.serial == 3)
    let coalesced = view.status()
    let newestTiming = coalesced.completedTiming
    Swag.require(coalesced.completedSimulationTick.known and coalesced.completedSimulationTick.value == 23)
    Swag.require(coalesced.replacedRequests == 0 and coalesced.skippedReadbacks == 1 and coalesced.lastSkippedReadbackFrame == 2)
    Swag.require(newestTiming.requestedAt == requested[2] and newestTiming.publishedAt >= firstTiming.publishedAt)
    Swag.require(published.reserved == 0 and device.waited == 0)
    var keptPose = false
    for frame in published.recent
    {
        keptPose = keptPose or frame.request.serial == 1
    }

    Swag.require(keptPose)

    for request in [4_u64, 5]
    {
        published.reserveReadback()
        published.current.request.serial = request
        published.startReadback(ref view, gpu, target)
    }

    published.forgetReadbacks()
    device.queueDone[0] = device.targetCopies[4].ticket.value
    published.publishReady(ref view, gpu, ref profiler)
    let afterDiscard = view.status()
    Swag.require(afterDiscard.completedFrame == 3 and view.takeFrame().width == 0 and published.reserved == 0)
    Swag.require(afterDiscard.skippedReadbacks == 1 and afterDiscard.lastSkippedReadbackFrame == 2)
    Swag.require(afterDiscard.completedTiming.requestedAt == newestTiming.requestedAt and
                 afterDiscard.completedTiming.publishedAt == newestTiming.publishedAt)
}

// The host can distinguish unread published images from requests and readbacks dropped earlier.
#test
{
    var view: View
    view.ready.init()
    var output: ViewOutput
    let publisher = ref output.published
    let frame = ref publisher.current
    frame.request.serial = 1
    frame.frame = Pixel.Image.create(1, 1, .RGBA8)
    publisher.publish(ref view, frame)
    Swag.require(not view.status().replacedUnreadFrames and not view.status().lastReplacedUnreadFrame)

    frame.request.serial = 2
    frame.frame = Pixel.Image.create(1, 1, .RGBA8)
    publisher.publish(ref view, frame)
    let replaced = view.status()
    Swag.require(replaced.completedFrame == 2 and replaced.replacedUnreadFrames == 1 and replaced.lastReplacedUnreadFrame == 1)
    Swag.require(not replaced.replacedRequests and not replaced.skippedReadbacks)
    var taken: u64
    Swag.require(view.takeFrame(ref taken).width == 1 and taken == 2)

    frame.request.serial = 3
    frame.frame = Pixel.Image.create(1, 1, .RGBA8)
    publisher.publish(ref view, frame)
    Swag.require(view.status().replacedUnreadFrames == 1)
    publisher.publish(ref view, frame)
    Swag.require(view.status().replacedUnreadFrames == 1)

    frame.request.serial = 4
    frame.failure = "the newer frame failed"
    publisher.publish(ref view, frame)
    let failed = view.status()
    Swag.require(failed.completedFrame == 4 and failed.replacedUnreadFrames == 2 and failed.lastReplacedUnreadFrame == 3)
    Swag.require(view.takeFrame(ref taken).pixels.isEmpty() and taken == 0)
}

// The host can count pending replacements separately from started requests and terminal failures.
#test
{
    var view: View
    view.ready.init()
    view.wake.init()
    let first = view.request({}, 20, 12, {})
    let initial = view.status()
    Swag.require(initial.requestedFrame == first and not initial.replacedRequests and not initial.lastReplacedFrame)

    let second = view.request({}, 24, 16, {})
    let third  = view.request({}, 32, 24, {}, picking: true)
    let coalesced = view.status()
    Swag.require(coalesced.requestedFrame == third and coalesced.replacedRequests == 2 and coalesced.lastReplacedFrame == second)

    // The rendering worker takes the newest pending request before the host submits another one.
    view.requested = false
    let fourth = view.request({}, 48, 36, {})
    let queued = view.status()
    Swag.require(queued.requestedFrame == fourth and queued.replacedRequests == 2 and queued.lastReplacedFrame == second)
    let fifth = view.request({}, 64, 48, {})
    let latest = view.status()
    Swag.require(latest.requestedFrame == fifth and latest.replacedRequests == 3 and latest.lastReplacedFrame == fourth)

    view.failDevice(String.from("device lost"))
    let later = view.request({}, 64, 48, {})
    let retired = view.status()
    Swag.require(retired.completedFrame == later and retired.deviceLost and retired.replacedRequests == 3 and retired.lastReplacedFrame == fourth)
}

// A lost device retires the newest owned view request and stops accepting work for that device.
#test
{
    for queued in [false, true]
    {
        var device: RecordingDevice
        device.holdQueues = true
        let gpu: IDevice = ref device
        let target       = expect gpu.createTarget({width: 32, height: 24})
        defer gpu.destroyTarget(target)
        var output: ViewOutput
        let published = ref output.published
        defer published.readback.release(gpu)
        var view:     View
        var profiler: FrameProfiler
        view.ready.init()
        view.wake.init()

        expect published.notifier.check("wait for frame copy")
        let copying = view.request({}, 32, 24, {})
        published.current.request = view.wanted
        view.requested = false
        published.reserveReadback()
        published.startReadback(ref view, gpu, target)
        let requested = queued ? view.request({}, 48, 36, {}) : copying

        published.notifier.indicateFailure(.VK_ERROR_DEVICE_LOST)
        published.publishReady(ref view, gpu, ref profiler)
        let status = view.status()
        Swag.require(status.requestedFrame == requested and status.completedFrame == requested and not view.hasRequest())
        Swag.require(status.failure == "cannot render the scene: wait for frame copy returned VkResult.VK_ERROR_DEVICE_LOST", status.failure)
        if queued
        {
            Swag.require(not status.completedTiming.requestedAt and not status.completedTiming.publishedAt)
        }
        else
        {
            Swag.require(status.completedTiming.requestedAt and status.completedTiming.publishedAt >= status.completedTiming.requestedAt)
        }

        let later = view.request({}, 64, 48, {})
        let retired = view.status()
        Swag.require(retired.requestedFrame == later and retired.completedFrame == later and not view.hasRequest())
        Swag.require(retired.failure == status.failure and not retired.completedTiming.publishedAt)

        // The device executor may already own a second reservation when it observes the loss.
        published.reserveReadback()
        published.startReadback(ref view, gpu, target)
        var serial = Swag.U64.Max
        Swag.require(view.takeFrame(ref serial).pixels.isEmpty() and serial == 0)
        Swag.require(published.reserved == 0 and published.hasReadbackRoom() and device.waited == 0)
        Swag.require(device.targetCopies.count == 1)
    }
}

// A renderer given a device thread records the passes of a view as jobs of the frame's graph,
// which the workers of the pool run while the device thread is free, and submits them from the
// device thread once they are all recorded. It draws what a renderer recording in place draws.
#test
{
    let scene = shadowedScene()
    var direct, pinned: RecordingDevice
    var ignored:        Array!{JobThread}
    renderFrames(ref scene, null, ref direct, ref ignored)

    var deviceThread: u64
    var probe:        Swag.Work
    var executor:     Swag.Executor
    executor.start()
    defer executor.close()
    probe.submit(func|ref deviceThread|() { deviceThread = Env.Process.currentThreadId() }, executor: ref executor)
    probe.wait()

    let gpu: IDevice = ref pinned
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    renderer.profiler().setEnabled(true)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        camera.yaw += Angle.fromDegrees(10)
    }

    // The passes recorded under the record job, each on a worker, and the submission followed
    // them on the device thread.
    let jobs   = renderer.frameStats().jobs
    var record = 0_u32
    var submit = 0_u32
    for job, index in jobs
    {
        if job.name == "record" and not job.parent
        {
            record = cast(u32, index + 1)
        }
        else if job.name == "submit" and not job.parent
        {
            submit = cast(u32, index + 1)
        }
    }

    Swag.require(record != 0 and submit != 0)
    var pieces = 0_u32
    var lastEnd: f64
    for job in jobs where job.parent == record
    {
        Swag.require(job.thread != deviceThread, job.name)
        lastEnd = Math.max(lastEnd, job.endMs)
        pieces  += 1
    }

    Swag.require(pieces > 1)
    Swag.require(jobs[submit - 1].thread == deviceThread and jobs[submit - 1].startMs >= lastEnd)
    var flushed, queued: JobTiming
    for job in jobs where job.parent == submit
    {
        if job.name == "flush graph records"
        {
            flushed = job
        }
        else if job.name == "submit graph queues"
        {
            queued = job
        }
    }

    Swag.require(flushed.name.count != 0 and queued.name.count != 0)
    Swag.require(flushed.thread == deviceThread and queued.thread == deviceThread and flushed.endMs <= queued.startMs)

    // Both renderers submitted the same lists of the same draws.
    Swag.require(pinned.submissions.count == direct.submissions.count)
    for submission, index in pinned.submissions
    {
        let expected = ref direct.submissions[index]
        Swag.require(submission.commands.count == expected.commands.count and submission.barriers.count == expected.barriers.count)
    }

    let draws    = drawsOf(pinned.lastPassInto(.Rgba16Float))
    let expected = drawsOf(direct.lastPassInto(.Rgba16Float))
    Swag.require(draws.count != 0 and draws.count == expected.count)
    for draw, index in draws
    {
        Swag.require(draw.indexCount == expected[index].indexCount and draw.constants.draw == expected[index].constants.draw)
    }
}

// A neutral glass shadow must still choose the dielectric transmission path.
#test
{
    let glass   = ShaderKey.ofMaterial(Material{transmission: 1}, 0)
    let clear   = ShaderKey.forPass(glass, .ShadowFilter, false, false)
    let diffuse = ShaderKey.forPass(0, .ShadowFilter, false, false)
    let pane    = ShaderKey.forPass(glass, .Transparent, false, false)
    let blend   = ShaderKey.ofMaterial(Material{transmission: 1, alphaMode: .Blend}, 0)
    Swag.require(pane.fallback().features() & .Transmission)
    Swag.require(ShaderKey.forPass(blend, .Transparent, false, false).fallback().features() & .Transmission)
    Swag.require(not (ShaderKey.forPass(glass, .Opaque, false, false).fallback().features() & .Transmission))
    Swag.require(clear.fallback().bits == clear.bits and clear.fallback().features() & .Transmission)
    Swag.require(diffuse.fallback().bits == diffuse.bits and clear.bits != diffuse.bits)
    Swag.require(ShaderKey.forPass(glass, .Shadow, false, false).fallback().bits == ShaderKey.forPass(0, .Shadow, false, false).fallback().bits)
}

// Panoramas of the same bytes in another channel order are other skies: each bakes its own
// environment, whose content the probes tell apart, and showing one again bakes nothing.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let options  = EnvironmentOptions{cubeSize: 16, specularSize: 16, sheenSize: 16}
    var red      = Pixel.Image.create(8, 4, .RGBA8)
    var blue     = Pixel.Image.create(8, 4, .BGRA8)
    for image in [ref red, ref blue]
    {
        let texels = image.pixels.storage()
        for texel in 8 * 4
        {
            texels[texel * 4]     = 255
            texels[texel * 4 + 1] = 0
            texels[texel * 4 + 2] = 0
            texels[texel * 4 + 3] = 255
        }
    }

    expect renderer.setEnvironment(red, options)
    let first = unwrap renderer.environment
    expect renderer.setEnvironment(blue, options)
    let second = renderer.environment
    Swag.require(renderer.environments.count == 2 and first != second and first.contentKey != second.contentKey)

    expect renderer.setEnvironment(red, options)
    Swag.require(renderer.environments.count == 2 and renderer.environment == first)
}

// Reserving a catalog does not serialize frame preparation. An active cell does.
#test
{
    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.deviceThread = ref executor
    let scene = shadowedScene()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    func prepareBatch(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, hold = false)->bool
    {
        var request = RenderView{camera: camera, target: target, settings: renderer.settings}
        var lastCamera = camera
        lastCamera.yaw += Angle.fromDegrees(20)
        var overlay = HoldingOverlay{renderer: renderer, eye: lastCamera.position(), hold: 2}
        let overlays: [1] IRenderOverlay = [ref overlay]
        if hold
        {
            request.overlays = overlays
        }

        let prepare = func(_: Threading.TaskJob) fail {}
        let done    = func(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) }
        for _ in 3
        {
            expect renderer.renderPrepared(world, prepare, request, done)
            request.camera.yaw += Angle.fromDegrees(10)
        }

        renderer.finishFrames()
        return renderer.frameSlots[0].early and renderer.frameSlots[1].early and (not hold or overlay.overlapped)
    }

    Swag.require(prepareBatch(ref renderer, ref world, camera, target))
    expect cells.reserveHlod(64, 64)
    Swag.require(renderer.meshStreaming and not renderer.hasStreamingDemand())
    Swag.require(prepareBatch(ref renderer, ref world, camera, target), "an empty HLOD reserve serialized preparation")
    Swag.require(prepareBatch(ref renderer, ref world, camera, target, hold: true))

    var files = documentFiles()
    let pack = expect WorldPack.open(writeWorldPack(ref files, "overlap.swagpack", 4, 60).toString())
    let mounted = expect cells.mountPack(ref pack)
    expect cells.prefetch(0, [StreamCellPlacement{mounted.firstMesh, Matrix4x4.createIdentity()}])
    Swag.require(renderer.hasStreamingDemand())
    Swag.require(not prepareBatch(ref renderer, ref world, camera, target), "active streaming overlapped preparation")

    let request = RenderView{camera: camera, target: target, settings: renderer.settings}
    let prepare = func(_: Threading.TaskJob) fail {}
    let done    = func(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) }
    let retire  = func|cells = ref cells|(_: Threading.TaskJob) fail { Swag.require(cells.remove(0)) }
    expect renderer.renderPrepared(ref world, prepare, request, done, prepareScene: retire)
    Threading.waitUntil("overlapped preparation after the last cell retires", func|renderer = ref renderer, world = ref world, request = ref request|()->bool
    {
        expect renderer.renderPrepared(world, func||(_: Threading.TaskJob) fail {}, deref request,
                                       func||(failure: maybe any) { Swag.require(not failure, Errors.message(failure)) })
        return renderer.frameSlots[renderer.frameSlot].early
    })
    renderer.finishFrames()
    Swag.require(renderer.meshStreaming and not renderer.hasStreamingDemand())
}
