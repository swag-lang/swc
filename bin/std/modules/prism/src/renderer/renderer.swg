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
    surface:      Vector4     // Metallic, roughness.
}

// One vertex as the forward pipeline reads it.
private struct Vertex
{
    position: Vector3
    normal:   Vector3
    texCoord: Vector2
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
// with one directional light that follows the camera and a sky and ground ambient term. Targets
// receive tone-mapped, sRGB-encoded colors.
#[Swag.NoCopy]
struct Renderer
{
    device:        IDevice
    singleSided:   PipelineHandle
    doubleSided:   PipelineHandle
    whiteTexture:  TextureHandle
    primitives:    Array!{GpuPrimitive}
    meshFirst:     Array!{u32}               // First primitive of each mesh in `primitives`.
    textures:      Array!{TextureHandle}     // GPU copy of each scene image.
    commands:      CommandList
}

impl Renderer
{
    private const VertexShader   = #include("shaders/forward.vert")
    private const FragmentShader = #include("shaders/forward.frag")

    // Creates a renderer and compiles its pipelines on `device`.
    func create(device: IDevice)->Renderer fail
    {
        var result = Renderer{device: device}

        let attributes: [3] VertexAttribute = [
            {location: 0, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.position))},
            {location: 1, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.normal))},
            {location: 2, format: .Float2, slot: 0, offset: cast(u32, #offsetof(Vertex.texCoord))}]
        let blocks:   [2] string = ["Frame", "Draw"]
        let samplers: [1] string = ["baseColorMap"]
        var desc = PipelineDesc{shaders: {cast(string, VertexShader), cast(string, FragmentShader)},
                                attributes: attributes,
                                uniformBlocks: blocks,
                                samplers: samplers}
        result.singleSided = try device.createPipeline(desc)
        desc.cullMode      = .None
        result.doubleSided = try device.createPipeline(desc)

        let white: [4] u8 = [255, 255, 255, 255]
        result.whiteTexture = try device.createTexture({width: 1, height: 1, mipmaps: false}, white)
        return result
    }

    mtd opDrop()
    {
        .release()
        .device.destroyPipeline(.singleSided)
        .device.destroyPipeline(.doubleSided)
        .device.destroyTexture(.whiteTexture)
    }

    // Releases the GPU copy of the uploaded scene.
    mtd release()
    {
        for primitive in .primitives
        {
            .device.destroyBuffer(primitive.vertices)
            .device.destroyBuffer(primitive.indices)
        }

        for texture in .textures
        {
            .device.destroyTexture(texture)
        }

        .primitives.clear()
        .meshFirst.clear()
        .textures.clear()
    }

    // Copies the geometry and images of `scene` to the GPU, replacing the previous scene.
    //
    // Missing normals are computed from the faces. The scene is not retained: pass the same scene
    // to [[Prism.Renderer.render]].
    mtd upload(scene: *const Scene) fail
    {
        .release()
        defer #fail .release()

        for image in scene.images
        {
            var pixels = image.convertedTo(.RGBA8)
            pixels.flip()
            let desc = TextureDesc{width: cast(u32, pixels.width), height: cast(u32, pixels.height)}
            .textures.add(try .device.createTexture(desc, pixels.pixels.toSlice()))
        }

        for mesh in scene.meshes
        {
            .meshFirst.add(cast(u32, .primitives.count))
            for primitive in mesh.primitives
            {
                let vertices = buildVertices(primitive)
                var gpu: GpuPrimitive
                gpu.material   = primitive.material
                gpu.indexCount = cast(u32, primitive.indices.count)
                gpu.vertices   = try .device.createBuffer(.Vertex, Swag.makeSlice(cast([*] const u8, vertices.buffer), vertices.count * #sizeof(Vertex)))
                gpu.indices    = try .device.createBuffer(.Index, Swag.makeSlice(cast([*] const u8, primitive.indices.buffer), primitive.indices.count * #sizeof(u32)))
                .primitives.add(gpu)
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

        for node, index in scene.nodes where node.mesh != NoMesh and node.mesh + 1 < .meshFirst.count
        {
            let model = transforms[index]
            for primitiveIndex in .meshFirst[node.mesh] until .meshFirst[node.mesh + 1]
            {
                let primitive = .primitives[primitiveIndex]
                var material: Material
                if primitive.material != NoMaterial
                {
                    material = scene.materials[primitive.material]
                }

                var draw: DrawUniforms
                draw.model        = model
                draw.normalMatrix = model.inverted().transposed()
                draw.baseColor    = material.baseColor
                draw.emissive     = {material.emissive.x, material.emissive.y, material.emissive.z, 0}
                draw.surface      = {material.metallic, material.roughness, 0, 0}

                var texture = .whiteTexture
                if material.baseColorTexture != NoTexture
                {
                    texture = .textures[material.baseColorTexture]
                }

                .commands.setPipeline(material.doubleSided ? .doubleSided : .singleSided)
                .commands.setVertexBuffer(0, primitive.vertices, cast(u32, #sizeof(Vertex)))
                .commands.setIndexBuffer(primitive.indices, .U32)
                .commands.setUniforms(1, draw)
                .commands.setTexture(0, texture)
                .commands.drawIndexed(primitive.indexCount)
            }
        }

        .commands.endPass()
        try .device.submit(ref .commands)
    }
}

// Interleaves the attributes of `primitive`, computing face normals when it has none.
private func buildVertices(primitive: *const Primitive)->Array!{Vertex}
{
    var result: #returntype
    result.resize(primitive.positions.count)
    for ref vertex, index in result
    {
        vertex.position = primitive.positions[index]
        if index < primitive.normals.count
        {
            vertex.normal = primitive.normals[index]
        }

        if index < primitive.texCoords.count
        {
            vertex.texCoord = primitive.texCoords[index]
        }
    }

    if primitive.normals.count == primitive.positions.count
    {
        return result
    }

    // Each vertex takes the area-weighted sum of the faces around it.
    for triangle in primitive.indices.count / 3
    {
        let a      = primitive.indices[triangle * 3]
        let b      = primitive.indices[triangle * 3 + 1]
        let c      = primitive.indices[triangle * 3 + 2]
        let normal = (result[b].position - result[a].position).cross(result[c].position - result[a].position)
        result[a].normal += normal
        result[b].normal += normal
        result[c].normal += normal
    }

    for ref vertex in result
    {
        let length = vertex.normal.length()
        vertex.normal = length > 0 ? vertex.normal * (1 / length) : Vector3{0, 1, 0}
    }

    return result
}
