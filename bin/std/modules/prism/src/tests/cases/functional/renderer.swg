#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// What one recorded draw binds.
struct RecordedDraw
{
    pipeline:   u32         // Pipeline id.
    vertices:   u32         // Vertex buffer id.
    stride:     u32         // Bytes between two vertices.
    material:   u64         // Offset of the material uniforms in the submitted data.
    uniforms:   u64         // Offset of the per-draw uniforms in the submitted data.
    textures:   [5] u32     // Texture id bound to each unit.
    samplers:   [5] u32     // Sampler id bound to each unit.
    indexCount: u32         // Indices drawn.
}

// Byte offsets of the normal and the tangent in one vertex of the forward pipeline.
const NormalOffset  = 12_u64
const TangentOffset = 32_u64

// Byte offsets of the base color, the normal scale and the texture coordinate rows in the
// material uniforms; each texture unit has two rows of four floats.
const BaseColorOffset   = 0_u64
const NormalScaleOffset = 40_u64
const TexCoordsOffset   = 48_u64

// Returns the draws of the last forward pass of `device`, with what each one binds.
func recordedDraws(device: RecordingDevice)->Array!{RecordedDraw}
{
    var result: #returntype
    var draw:   RecordedDraw
    let pass = device.lastPassInto(.Rgba16Float)
    for command in pass.commands
    {
        switch command.kind
        {
        case .SetPipeline:
            draw.pipeline = command.pipeline.id

        case .SetVertexBuffer:
            draw.vertices = command.buffer.id
            draw.stride   = command.stride

        case .SetUniforms where command.slot == 1:
            draw.material = command.dataOffset

        case .SetUniforms where command.slot == 2:
            draw.uniforms = command.dataOffset

        case .SetTexture:
            draw.textures[command.slot] = command.texture.id
            draw.samplers[command.slot] = command.sampler.id

        case .DrawIndexed:
            draw.indexCount = command.count
            result.add(draw)

        default:
            break
        }
    }

    return result
}

// Returns the uniform data of the last forward pass of `device`.
func forwardUniforms(device: RecordingDevice)->Array!{u8}
{
    return device.lastPassInto(.Rgba16Float).uniforms
}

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

// Each image gets one texture per role materials read it in, sRGB for colors and linear for
// data, and a texture a material does not have binds a neutral stand-in.
#test
{
    var scene: Scene
    for 3
    {
        let white: [4] u8 = [255, 255, 255, 255]
        scene.images.add(Pixel.Image.create(1, 1, .RGBA8, white))
    }

    // Texture `n` reads image `n`; texture 9 does not exist.
    for image in 3
    {
        scene.textures.add(Texture{image: cast(u32, image)})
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
    var renderer = expect Renderer.create(ref device)
    render(ref device, ref renderer, ref scene)

    // The renderer's white and flat stand-ins come first, then the images in order.
    let textures = device.textures
    Swag.require(textures.count == 6)
    Swag.require(textures[0].desc.format == .Rgba8 and textures[1].desc.format == .Rgba8)
    Swag.require(textures[2].desc.format == .Rgba8Srgb and textures[3].desc.format == .Rgba8)
    Swag.require(textures[4].desc.format == .Rgba8Srgb and textures[5].desc.format == .Rgba8)
    let white       = textures[0].id
    let flat        = textures[1].id
    let firstColor  = textures[2].id
    let firstData   = textures[3].id
    let secondColor = textures[4].id
    let secondData  = textures[5].id

    let draws = recordedDraws(device)
    Swag.require(draws.count == 2)
    let first:  [5] u32 = [firstColor, white, firstData, white, secondColor]
    let second: [5] u32 = [secondColor, white, flat, secondData, white]
    for unit in 5
    {
        Swag.require(draws[0].textures[unit] == first[unit])
        Swag.require(draws[1].textures[unit] == second[unit])
    }

    // Without a normal texture the normal scale is zero, so the flat stand-in is exact.
    let uniforms = forwardUniforms(device)
    Swag.require(readF32(uniforms.toSlice(), draws[0].material + NormalScaleOffset) == 0.5)
    Swag.require(readF32(uniforms.toSlice(), draws[1].material + NormalScaleOffset) == 0)
}

// Each texture unit reads through the device sampler of its scene sampler, or a default one, and
// receives the coordinate set and the texture transform of its reference.
#test
{
    var scene: Scene
    let white: [4] u8 = [255, 255, 255, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, white))
    scene.samplers.add(Sampler{wrapS: .ClampToEdge, wrapT: .MirroredRepeat, magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    scene.textures.add(Texture{image: 0, sampler: 0})
    scene.textures.add(Texture{image: 0})

    with var material = Material{}
    {
        .setTexture(.BaseColor, {texture: 0, transform: {offset: {0.5, 0.25}, rotation: Angle.fromRadians(ConstF32.Pi / 2), scale: {2, 3}}})
        .setTexture(.Emissive, {texture: 1, texCoord: 1})
    }

    scene.materials.add(material)
    place(ref scene, triangle(0))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    let created = device.samplers.count
    render(ref device, ref renderer, ref scene)

    // Upload creates one device sampler per scene sampler, with the same modes.
    Swag.require(device.samplers.count > created)
    let desc = device.samplers[created]
    Swag.require(desc.addressU == .ClampToEdge and desc.addressV == .MirroredRepeat)
    Swag.require(desc.magFilter == .Nearest and desc.minFilter == .Nearest and desc.mipFilter == .None)

    let draws = recordedDraws(device)
    Swag.require(draws.count == 1)
    let draw = draws[0]
    Swag.require(draw.samplers[ForwardPass.BaseColorUnit] != 0)
    Swag.require(draw.samplers[ForwardPass.EmissiveUnit] != 0)
    Swag.require(draw.samplers[ForwardPass.BaseColorUnit] != draw.samplers[ForwardPass.EmissiveUnit])
    Swag.require(draw.samplers[ForwardPass.NormalUnit] == draw.samplers[ForwardPass.EmissiveUnit])

    // Scaled by (2, 3) then turned a quarter, (u, v) reads at (3v + 0.5, 0.25 - 2u).
    let uniforms = forwardUniforms(device)
    let base     = draw.material + TexCoordsOffset + ForwardPass.BaseColorUnit * 32
    Swag.require(readVector4(uniforms.toSlice(), base).isEqualEpsilon({0, 3, 0.5, 0}, 1e-5))
    Swag.require(readVector4(uniforms.toSlice(), base + 16).isEqualEpsilon({-2, 0, 0.25, 0}, 1e-5))
    let emissive = draw.material + TexCoordsOffset + ForwardPass.EmissiveUnit * 32
    Swag.require(readVector4(uniforms.toSlice(), emissive).isEqualEpsilon({1, 0, 0, 1}))
    Swag.require(readVector4(uniforms.toSlice(), emissive + 16).isEqualEpsilon({0, 1, 0, 0}))
}

// A primitive without a material draws single-sided with the default white surface.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))
    scene.materials.add(Material{baseColor: {0, 1, 0, 1}, doubleSided: true})
    place(ref scene, triangle(0))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    render(ref device, ref renderer, ref scene)

    let draws = recordedDraws(device)
    Swag.require(draws.count == 2 and draws[0].pipeline != draws[1].pipeline)
    let uniforms = forwardUniforms(device)
    Swag.require(readVector4(uniforms.toSlice(), draws[0].material + BaseColorOffset).isEqualEpsilon({1, 1, 1, 1}))
    Swag.require(readVector4(uniforms.toSlice(), draws[1].material + BaseColorOffset).isEqualEpsilon({0, 1, 0, 1}))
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

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    render(ref device, ref renderer, ref scene)

    let draws = recordedDraws(device)
    Swag.require(draws.count == 4)
    let plain    = device.pipeline(draws[0].pipeline)
    let twice    = device.pipeline(draws[1].pipeline)
    let mirrored = device.pipeline(draws[2].pipeline)
    let twoSided = device.pipeline(draws[3].pipeline)
    Swag.require(plain.cullMode == .Back and plain.frontFace == .CounterClockwise)
    Swag.require(mirrored.cullMode == .Back and mirrored.frontFace == .Clockwise)
    Swag.require(twoSided.cullMode == .None and twoSided.frontFace == .Clockwise)
    Swag.require(twice.id == plain.id)
}

// Missing normals come from the faces, given normals are kept, and tangents are computed only
// where texture coordinates give them a direction.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))

    var given = triangle(NoMaterial)
    for 3
    {
        given.normals.add(Vector3{0, 1, 0})
    }

    place(ref scene, #move given)

    // Image rows run down, so the first vertex sits at the bottom of the texture.
    var mapped = triangle(NoMaterial)
    let texCoords: [3] Vector2 = [{0, 1}, {1, 1}, {0, 0}]
    mapped.texCoordSets.resize(1)
    mapped.texCoordSets[0].add(texCoords)
    place(ref scene, #move mapped)

    // A face without area leaves an arbitrary up normal.
    var degenerate = triangle(NoMaterial)
    for ref position in degenerate.positions
    {
        deref position = {2, 2, 2}
    }

    place(ref scene, #move degenerate)

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    render(ref device, ref renderer, ref scene)

    let draws = recordedDraws(device)
    Swag.require(draws.count == 4)

    // Read the attributes of vertex `index` of `draw` in its vertex buffer.
    func normal(device: RecordingDevice, draw: RecordedDraw, index: u64)->Vector3
    {
        return readVector3(device.contents[draw.vertices - 1].toSlice(), index * draw.stride + NormalOffset)
    }

    func tangent(device: RecordingDevice, draw: RecordedDraw, index: u64)->Vector4
    {
        return readVector4(device.contents[draw.vertices - 1].toSlice(), index * draw.stride + TangentOffset)
    }

    Swag.require(draws[0].stride == 56)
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
// the roots reach are drawn. The scene color target stays pooled between frames.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    Swag.require(device.liveCount() == 8)
    let fixed = device.liveCount() + 1

    var three: Scene
    for 3
    {
        place(ref three, triangle(NoMaterial))
    }

    render(ref device, ref renderer, ref three)
    Swag.require(device.liveCount() == fixed + 6)
    Swag.require(recordedDraws(device).count == 3)

    // A node that is no longer listed as a root is not drawn.
    three.roots.removeBack()
    render(ref device, ref renderer, ref three)
    Swag.require(device.liveCount() == fixed + 6)
    Swag.require(recordedDraws(device).count == 2)

    var one: Scene
    place(ref one, triangle(NoMaterial))
    render(ref device, ref renderer, ref one)
    Swag.require(device.liveCount() == fixed + 2)

    renderer.release()
    Swag.require(device.liveCount() == fixed)
}

// A failed upload releases what it created and leaves nothing to draw.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)

    var scene: Scene
    place(ref scene, triangle(NoMaterial))
    place(ref scene, triangle(NoMaterial))
    expect renderer.upload(ref scene)
    Swag.require(device.liveCount() == 12)

    device.bufferQuota = 3
    var error: Swag.Error
    discard catch renderer.upload(ref scene) into error
    Swag.require(Errors.message(error.value()) == "the recording device is out of buffers")
    Swag.require(device.liveCount() == 8)

    // The scene the renderer no longer holds is not drawn, even though its world places meshes.
    let gpu: IDevice = ref device
    let target       = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(recordedDraws(device).isEmpty())
}

// The exposure reaches the forward pass, which stores pre-exposed radiance, and the tone mapper
// and background reach the output pass.
#test
{
    var scene: Scene
    place(ref scene, triangle(NoMaterial))

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device)
    renderer.settings.exposure   = Exposure.fromEv100(2)
    renderer.settings.toneMapper = .Aces
    render(ref device, ref renderer, ref scene)

    let exposure = readF32(forwardUniforms(device).toSlice(), #offsetof(FrameUniforms.exposure))
    Swag.require(Math.abs(exposure - 1 / (1.2 * 4)) < Tolerance)
    Swag.require(Math.abs(Exposure.fromCamera(16, 1 / 100.0, 100).ev100() - Math.log2(cast(f32, 25600))) < 0.001)

    let output = device.submissions.back()
    let mapper = Math.make32(output.uniforms[19], output.uniforms[18], output.uniforms[17], output.uniforms[16])
    Swag.require(mapper == cast(u32, ToneMapper.Aces))
    Swag.require(device.targetDescs[output.commands[0].target.id - 1].format == .Rgba8)
}
