#global internal

using Core, Core.Math

// Per-frame constants of the forward shaders, in std140 layout.
struct FrameUniforms
{
    viewProjection: Matrix4x4
    cameraPosition: Vector4
    lightDirection: Vector4     // Unit direction toward the light, in world space.
    lightColor:     Vector4
    skyColor:       Vector4
    groundColor:    Vector4
    exposure:       Vector4     // Exposure scale in X.
}

// Per-material constants of the forward shaders, in std140 layout.
struct MaterialUniforms
{
    baseColor: Vector4
    emissive:  Vector4
    surface:   Vector4     // Metallic, roughness, normal scale, occlusion strength.
}

// Per-draw constants of the forward shaders, in std140 layout.
struct DrawUniforms
{
    model:        Matrix4x4
    normalMatrix: Matrix4x4
}

// One vertex as the forward pipeline reads it.
struct Vertex
{
    position: Vector3
    normal:   Vector3
    texCoord: Vector2
    tangent:  Vector4     // Zero when the primitive has no texture coordinates.
}

// Draws the opaque primitives kept by culling into the linear HDR scene color.
//
// The draws arrive sorted by pipeline, then material, then instance, so the pass binds a
// pipeline, a material and a vertex buffer only when it changes. Every covered sample gets
// pre-exposed linear radiance with an alpha of one; uncovered samples keep zero, which the output
// pass reads as coverage.
//
// Environment lighting is today the sky and ground term of the frame constants. The prefiltered
// environment of image-based lighting binds here, once for the pass, on the texture units after
// the material maps; a shadow pass declared before this one writes the shadow maps it reads.
struct ForwardPass
{
    renderer: *const Renderer
    world:    *const RenderWorld
    frame:    FrameUniforms
    color:    GraphResource     // Scene color it draws into.
}

impl ForwardPass
{
    // Uniform block bindings of the forward pipeline.
    const FrameBinding    = 0_u32
    const MaterialBinding = 1_u32
    const DrawBinding     = 2_u32

    // Texture units of the forward pipeline, in the order of its samplers.
    const BaseColorUnit         = 0_u32
    const MetallicRoughnessUnit = 1_u32
    const NormalUnit            = 2_u32
    const OcclusionUnit         = 3_u32
    const EmissiveUnit          = 4_u32
    const MaterialUnitCount     = 5_u32

    // The light grid: its uniform block, then its light buffer and shadow atlas after the
    // material maps.
    const LightBinding = 3_u32
    const LightUnit    = 5_u32

    // Names of the uniform blocks and samplers, by binding and unit.
    const UniformBlocks: [4] string = ["Frame", "Material", "Draw", LightGrid.UniformBlockName]
    const Samplers: [7] string      = ["baseColorMap", "metallicRoughnessMap", "normalMap", "occlusionMap", "emissiveMap",
                                       LightGrid.SamplerNames[0], LightGrid.SamplerNames[1]]
}

impl IRenderPass for ForwardPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        let renderer = .renderer
        let world    = .world
        commands.beginPass(graph.target(.color), {0, 0, 0, 0})
        commands.setUniforms(FrameBinding, .frame)
        renderer.lightGrid.bind(commands, LightUnit, LightBinding)

        var variant   = Swag.U32.Max
        var material  = Swag.U32.Max
        var primitive = Swag.U32.Max
        for key in renderer.drawKeys
        {
            let item = renderer.drawItems[key & Renderer.DrawIndexMask]
            let gpu  = ref renderer.primitives[item.primitive]

            let keyVariant = cast(u32, key >> Renderer.VariantShift)
            if keyVariant != variant
            {
                commands.setPipeline(renderer.forwardPipelines[keyVariant])
                variant = keyVariant
            }

            if gpu.material != material
            {
                let surface = ref renderer.materials[gpu.material]
                commands.setUniforms(MaterialBinding, surface.uniforms)
                for unit in MaterialUnitCount
                {
                    commands.setTexture(unit, surface.textures[unit])
                }

                material = gpu.material
            }

            if item.primitive != primitive
            {
                commands.setVertexBuffer(0, gpu.vertices, cast(u32, #sizeof(Vertex)))
                commands.setIndexBuffer(gpu.indices, .U32)
                primitive = item.primitive
            }

            commands.setUniforms(DrawBinding, DrawUniforms{world.transforms[item.instance], world.normalMatrices[item.instance]})
            commands.drawIndexed(gpu.indexCount)
        }

        commands.endPass()
    }
}
