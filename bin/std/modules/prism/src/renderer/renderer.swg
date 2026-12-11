#global public

using Core, Core.Math

// Per-frame constants of the forward shaders, in std140 layout.
private struct FrameUniforms
{
    viewProjection: Matrix4x4
    cameraPosition: Vector4
    lightDirection: Vector4     // Unit direction toward the light, in world space.
    lightColor:     Vector4
    skyColor:       Vector4
    groundColor:    Vector4
}

// Per-draw constants of the forward shaders, in std140 layout.
private struct DrawUniforms
{
    model:        Matrix4x4
    normalMatrix: Matrix4x4
    baseColor:    Vector4
    emissive:     Vector4
    surface:      Vector4     // Metallic, roughness, normal scale, occlusion strength.
}

// One vertex as the forward pipeline reads it.
private struct Vertex
{
    position: Vector3
    normal:   Vector3
    texCoord: Vector2
    tangent:  Vector4     // Zero when the primitive has no texture coordinates.
}

// GPU copy of one scene primitive.
private struct GpuPrimitive
{
    vertices:   BufferHandle
    indices:    BufferHandle
    indexCount: u32
    material:   u32
}

// Draws a [[Prism.Scene]] through an [[Prism.IDevice]], with physically based shading.
//
// The renderer borrows the device, which must outlive it. [[Prism.Renderer.upload]] copies a
// scene's geometry and images to the GPU; [[Prism.Renderer.render]] then draws that scene from a
// camera into a target as many times as needed. Shading follows the glTF metallic-roughness model
// with one directional light that follows the camera and a sky and ground ambient term. Every
// material texture is applied: base color, metallic-roughness, tangent-space normal, ambient
// occlusion and emissive. Targets receive tone-mapped, sRGB-encoded colors.
#[Swag.NoCopy]
struct Renderer
{
    device:              IDevice
    singleSided:         PipelineHandle
    doubleSided:         PipelineHandle
    mirroredSingleSided: PipelineHandle            // `singleSided` for nodes whose transform mirrors them.
    mirroredDoubleSided: PipelineHandle            // `doubleSided` for nodes whose transform mirrors them.
    whiteTexture:        TextureHandle             // Stands for a missing color, metallic-roughness or occlusion texture.
    flatTexture:         TextureHandle             // Stands for a missing normal texture.
    primitives:          Array!{GpuPrimitive}
    meshFirst:           Array!{u32}               // First primitive of each mesh in `primitives`.
    colorTextures:       Array!{TextureHandle}     // sRGB copy of each scene image a material reads as a color.
    dataTextures:        Array!{TextureHandle}     // Linear copy of each scene image a material reads as data.
    commands:            CommandList
}

impl Renderer
{
    private const VertexShader   = #include("shaders/forward.vert")
    private const FragmentShader = #include("shaders/forward.frag")

    // Texture units of the forward pipeline, in the order of its samplers.
    private const BaseColorUnit         = 0_u32
    private const MetallicRoughnessUnit = 1_u32
    private const NormalUnit            = 2_u32
    private const OcclusionUnit         = 3_u32
    private const EmissiveUnit          = 4_u32

    // Creates a renderer and compiles its pipelines on `device`.
    func create(device: IDevice)->Renderer fail
    {
        var result = Renderer{device: device}

        let attributes: [4] VertexAttribute = [
            {location: 0, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.position))},
            {location: 1, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.normal))},
            {location: 2, format: .Float2, slot: 0, offset: cast(u32, #offsetof(Vertex.texCoord))},
            {location: 3, format: .Float4, slot: 0, offset: cast(u32, #offsetof(Vertex.tangent))}]
        let blocks:   [2] string = ["Frame", "Draw"]
        let samplers: [5] string = ["baseColorMap", "metallicRoughnessMap", "normalMap", "occlusionMap", "emissiveMap"]
        var desc = PipelineDesc{shaders: {cast(string, VertexShader), cast(string, FragmentShader)},
                                attributes: attributes,
                                uniformBlocks: blocks,
                                samplers: samplers}
        result.singleSided         = try device.createPipeline(desc)
        desc.cullMode              = .None
        result.doubleSided         = try device.createPipeline(desc)
        desc.frontFace             = .Clockwise
        result.mirroredDoubleSided = try device.createPipeline(desc)
        desc.cullMode              = .Back
        result.mirroredSingleSided = try device.createPipeline(desc)

        // White leaves every factor as is, and the flat normal leaves the surface normal unchanged.
        let white: [4] u8 = [255, 255, 255, 255]
        let flat:  [4] u8 = [128, 128, 255, 255]
        result.whiteTexture = try device.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, white)
        result.flatTexture  = try device.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, flat)
        return result
    }

    mtd opDrop()
    {
        .release()
        .device.destroyPipeline(.singleSided)
        .device.destroyPipeline(.doubleSided)
        .device.destroyPipeline(.mirroredSingleSided)
        .device.destroyPipeline(.mirroredDoubleSided)
        .device.destroyTexture(.whiteTexture)
        .device.destroyTexture(.flatTexture)
    }

    // Releases the GPU copy of the uploaded scene.
    mtd release()
    {
        for primitive in .primitives
        {
            .device.destroyBuffer(primitive.vertices)
            .device.destroyBuffer(primitive.indices)
        }

        for texture in .colorTextures
        {
            .device.destroyTexture(texture)
        }

        for texture in .dataTextures
        {
            .device.destroyTexture(texture)
        }

        .primitives.clear()
        .meshFirst.clear()
        .colorTextures.clear()
        .dataTextures.clear()
    }

    // Copies the geometry and images of `scene` to the GPU, replacing the previous scene.
    //
    // Missing normals are computed from the faces, and missing tangents from the faces and texture
    // coordinates. Only the images that materials use are copied. The scene is not retained: pass
    // the same scene to [[Prism.Renderer.render]].
    mtd upload(scene: *const Scene) fail
    {
        .release()
        defer #fail .release()

        // An image holds sRGB values where a material reads it as a color, linear data elsewhere.
        // One read both ways gets two textures.
        func mark(uses: *Array!{bool}, image: u32)
        {
            if image < uses.count
            {
                uses[image] = true
            }
        }

        var colorUse: Array!{bool}
        var dataUse:  Array!{bool}
        colorUse.resize(scene.images.count)
        dataUse.resize(scene.images.count)
        for material in scene.materials
        {
            mark(ref colorUse, scene.imageOf(material.texture(.BaseColor)))
            mark(ref colorUse, scene.imageOf(material.texture(.Emissive)))
            mark(ref dataUse, scene.imageOf(material.texture(.MetallicRoughness)))
            mark(ref dataUse, scene.imageOf(material.texture(.Normal)))
            mark(ref dataUse, scene.imageOf(material.texture(.Occlusion)))
        }

        .colorTextures.resize(scene.images.count)
        .dataTextures.resize(scene.images.count)
        for image, index in scene.images where colorUse[index] or dataUse[index]
        {
            var pixels = image.convertedTo(.RGBA8)
            pixels.flip()
            var desc = TextureDesc{width: cast(u32, pixels.width), height: cast(u32, pixels.height)}
            if colorUse[index]
            {
                .colorTextures[index] = try .device.createTexture(desc, pixels.pixels.toSlice())
            }

            if dataUse[index]
            {
                desc.format          = .Rgba8
                .dataTextures[index] = try .device.createTexture(desc, pixels.pixels.toSlice())
            }
        }

        for mesh in scene.meshes
        {
            .meshFirst.add(cast(u32, .primitives.count))
            for primitive in mesh.primitives
            {
                // Listed before its buffers exist, so that a failure releases the ones created.
                .primitives.add(GpuPrimitive{material: primitive.material, indexCount: cast(u32, primitive.indices.count)})
                let gpu      = .primitives.backPtr()
                let vertices = buildVertices(primitive)
                gpu.vertices = try .device.createBuffer(.Vertex, Swag.makeSlice(cast([*] const u8, vertices.buffer), vertices.count * #sizeof(Vertex)))
                gpu.indices  = try .device.createBuffer(.Index, Swag.makeSlice(cast([*] const u8, primitive.indices.buffer), primitive.indices.count * #sizeof(u32)))
            }
        }

        .meshFirst.add(cast(u32, .primitives.count))
    }

    // Draws the uploaded `scene` seen from `camera` into `target`, after clearing it to `background`.
    //
    // `background` is a display color, written as is. `aspect` is the target width divided by its
    // height.
    mtd render(scene: *const Scene, camera: OrbitCamera, target: TargetHandle, aspect: f32, background: Vector4) fail
    {
        let view       = camera.viewMatrix()
        let eye        = camera.position()
        let transforms = scene.worldTransforms()
        let reached    = scene.reachedNodes()

        // The key light comes from above and to the left of the viewer, wherever it stands.
        let forward = (camera.target - eye).normalized()
        let right   = forward.cross({0, 1, 0}).normalized()
        let up      = right.cross(forward)
        let toLight = (up * 0.7 - right * 0.4 - forward * 0.6).normalized()

        var frame: FrameUniforms
        frame.viewProjection = view.multiplied(camera.projectionMatrix(aspect))
        frame.cameraPosition = {eye.x, eye.y, eye.z, 1}
        frame.lightDirection = {toLight.x, toLight.y, toLight.z, 0}
        frame.lightColor     = {2.6, 2.5, 2.4, 1}
        frame.skyColor       = {0.42, 0.45, 0.5, 1}
        frame.groundColor    = {0.18, 0.17, 0.16, 1}

        .commands.clear()
        .commands.beginPass(target, background)
        .commands.setUniforms(0, frame)

        for node, index in scene.nodes where node.mesh != NoMesh and node.mesh + 1 < .meshFirst.count and reached[index]
        {
            let model = transforms[index]

            // A mirroring transform turns the outside of its triangles toward the inside.
            let mirrored = model.determinant() < 0
            for primitiveIndex in .meshFirst[node.mesh] until .meshFirst[node.mesh + 1]
            {
                let primitive = .primitives[primitiveIndex]
                var material: Material
                if primitive.material != NoMaterial
                {
                    material = scene.materials[primitive.material]
                }

                // Without a normal texture the scale is zero, so the flat normal is exact.
                let normalTexture = .texture(.dataTextures, scene.imageOf(material.texture(.Normal)), .flatTexture)
                let normalScale   = normalTexture.id != .flatTexture.id ? material.normalScale : 0

                var draw: DrawUniforms
                draw.model        = model
                draw.normalMatrix = model.inverted().transposed()
                draw.baseColor    = material.baseColor
                draw.emissive     = {material.emissive.x, material.emissive.y, material.emissive.z, 0}
                draw.surface      = {material.metallic, material.roughness, normalScale, material.occlusionStrength}

                if mirrored
                {
                    .commands.setPipeline(material.doubleSided ? .mirroredDoubleSided : .mirroredSingleSided)
                }
                else
                {
                    .commands.setPipeline(material.doubleSided ? .doubleSided : .singleSided)
                }
                .commands.setVertexBuffer(0, primitive.vertices, cast(u32, #sizeof(Vertex)))
                .commands.setIndexBuffer(primitive.indices, .U32)
                .commands.setUniforms(1, draw)
                .commands.setTexture(BaseColorUnit, .texture(.colorTextures, scene.imageOf(material.texture(.BaseColor)), .whiteTexture))
                .commands.setTexture(MetallicRoughnessUnit, .texture(.dataTextures, scene.imageOf(material.texture(.MetallicRoughness)), .whiteTexture))
                .commands.setTexture(NormalUnit, normalTexture)
                .commands.setTexture(OcclusionUnit, .texture(.dataTextures, scene.imageOf(material.texture(.Occlusion)), .whiteTexture))
                .commands.setTexture(EmissiveUnit, .texture(.colorTextures, scene.imageOf(material.texture(.Emissive)), .whiteTexture))
                .commands.drawIndexed(primitive.indexCount)
            }
        }

        .commands.endPass()
        try .device.submit(ref .commands)
    }

    // Returns the uploaded copy in `textures` of `image`, or `fallback` when there is none.
    private mtd const texture(textures: Array!{TextureHandle}, image: u32, fallback: TextureHandle)->TextureHandle
    {
        if image < textures.count and textures[image].isValid()
        {
            return textures[image]
        }

        return fallback
    }
}

// Interleaves the attributes of `primitive`, computing the normals and tangents it lacks.
private func buildVertices(primitive: *const Primitive)->Array!{Vertex}
{
    let count     = primitive.positions.count
    let texCoords = primitive.texCoords()
    var result: #returntype
    result.resize(count)
    for ref vertex, index in result
    {
        vertex.position = primitive.positions[index]
        if index < primitive.normals.count
        {
            vertex.normal = primitive.normals[index]
        }

        if index < texCoords.count
        {
            vertex.texCoord = texCoords[index]
        }

        if index < primitive.tangents.count
        {
            vertex.tangent = primitive.tangents[index]
        }
    }

    if primitive.normals.count != count
    {
        computeNormals(ref result, primitive.indices)
    }

    if primitive.tangents.count != count and primitive.texCoords().count == count
    {
        computeTangents(ref result, primitive.indices)
    }

    return result
}

// Gives each vertex the area-weighted sum of the face normals around it.
private func computeNormals(vertices: *Array!{Vertex}, indices: Array!{u32})
{
    for triangle in indices.count / 3
    {
        let a      = indices[triangle * 3]
        let b      = indices[triangle * 3 + 1]
        let c      = indices[triangle * 3 + 2]
        let normal = (vertices[b].position - vertices[a].position).cross(vertices[c].position - vertices[a].position)
        vertices[a].normal += normal
        vertices[b].normal += normal
        vertices[c].normal += normal
    }

    for ref vertex in deref vertices
    {
        let length = vertex.normal.length()
        vertex.normal = length > 0 ? vertex.normal * (1 / length) : Vector3{0, 1, 0}
    }
}

// Gives each vertex a tangent along increasing U, from the faces around it.
//
// glTF image rows run downward, so the bitangent follows decreasing V, as MikkTSpace gives for a
// glTF export. A vertex whose faces have no usable texture mapping keeps a zero tangent, which
// the shaders read as no tangent frame.
private func computeTangents(vertices: *Array!{Vertex}, indices: Array!{u32})
{
    var tangents:   Array!{Vector3}
    var bitangents: Array!{Vector3}
    tangents.resize(vertices.count)
    bitangents.resize(vertices.count)

    for triangle in indices.count / 3
    {
        let a     = indices[triangle * 3]
        let b     = indices[triangle * 3 + 1]
        let c     = indices[triangle * 3 + 2]
        let edge1 = vertices[b].position - vertices[a].position
        let edge2 = vertices[c].position - vertices[a].position
        let du1   = vertices[b].texCoord.x - vertices[a].texCoord.x
        let du2   = vertices[c].texCoord.x - vertices[a].texCoord.x
        let dv1   = vertices[a].texCoord.y - vertices[b].texCoord.y
        let dv2   = vertices[a].texCoord.y - vertices[c].texCoord.y
        let area  = du1 * dv2 - du2 * dv1     // Twice the signed area of the face in texture space.
        if area == 0
        {
            continue
        }

        // Solve the edges for the position derivatives along U and V.
        let inverse   = 1 / area
        let tangent   = (edge1 * dv2 - edge2 * dv1) * inverse
        let bitangent = (edge2 * du1 - edge1 * du2) * inverse
        tangents[a]   += tangent
        tangents[b]   += tangent
        tangents[c]   += tangent
        bitangents[a] += bitangent
        bitangents[b] += bitangent
        bitangents[c] += bitangent
    }

    for ref vertex, index in deref vertices
    {
        // Keep the part of the tangent across the normal, then orient the bitangent.
        let normal  = vertex.normal
        let tangent = tangents[index] - normal * normal.dot(tangents[index])
        let length  = tangent.length()
        if length <= 1e-12
        {
            continue
        }

        let unit = tangent * (1 / length)
        let sign: f32 = normal.cross(unit).dot(bitangents[index]) < 0 ? -1 : 1
        vertex.tangent = {unit.x, unit.y, unit.z, sign}
    }
}
