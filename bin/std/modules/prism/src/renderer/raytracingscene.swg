#global internal

using Core, Core.Math

// What the ray tracing scene keeps of one primitive the renderer uploaded.
struct RayPrimitive
{
    traced:   bool           // Whether rays see it: transparent materials let them through.
    opaque:   bool           // Whether its hits are final without reading its alpha.
    material: u32            // Record in the material table.
    vertices: Descriptor     // Its vertex buffer in the buffer table.
    indices:  Descriptor     // Its index buffer in the buffer table.
}

// One instance of the top level: a traced primitive placed by an instance of the render world.
struct RayInstance
{
    transform: Matrix4x4     // Object to world, for row vectors.
    primitive: u32           // Index of the primitive in the renderer.
    mirrored:  bool          // Whether the transform mirrors the primitive, which flips its facing.
}

// The record of one instance of the top level that hit shading reads, two texels: see the top
// of `lighting/shaders/raytracing.glsl`. The custom index of the instance names it.
struct RayInstanceRecord
{
    vertices: u32         // Index of the vertex buffer in the buffer table.
    indices:  u32         // Index of the index buffer in the buffer table.
    material: u32         // Record in the material table.
    flags:    u32
    unused:   [4] u32
}

#assert(#sizeof(RayInstanceRecord) == 32)

// The simplified material hit shading reads, four texels: see `lighting/shaders/raytracing.glsl`.
struct RayMaterialRecord
{
    baseColor:        Vector4     // Linear base color and opacity.
    emissive:         Vector3     // Emitted radiance, the strength applied.
    alphaCutoff:      f32
    metallic:         f32
    roughness:        f32
    emissiveSampler:  u32         // Index in the sampler table.
    unused:           u32
    baseColorTexture: u32         // Index in the texture table, zero for none.
    baseColorSampler: u32
    emissiveTexture:  u32
    flags:            u32         // RayMaterialRecord.Masked and its siblings.
}

#assert(#sizeof(RayMaterialRecord) == 64)

impl RayMaterialRecord
{
    const Masked      = 1_u32     // Its alpha decides whether a ray passes.
    const Blend       = 2_u32     // Rays pass through it.
    const DoubleSided = 4_u32     // Both faces are front faces.
    const Unlit       = 8_u32     // It shows its base color whatever the light.

    // Returns the record of `material`, whose base color and emissive maps are the given table
    // entries, zero for none. Only the first texture coordinates are read, without transform.
    func from(material: Material, baseColorTexture, baseColorSampler, emissiveTexture, emissiveSampler: u32)->RayMaterialRecord
    {
        var result: #returntype
        with material
        {
            result.baseColor   = .baseColor
            result.emissive    = .emissive * .emissiveStrength
            result.alphaCutoff = .alphaMode == .Mask ? .alphaCutoff : 0
            result.metallic    = .metallic
            result.roughness   = .roughness
            result.flags       = (.alphaMode == .Mask ? Masked : 0) |
                                 (.alphaMode == .Blend ? Blend : 0) |
                                 (.doubleSided ? DoubleSided : 0) |
                                 (.unlit ? Unlit : 0)
        }

        result.baseColorTexture = baseColorTexture
        result.baseColorSampler = baseColorSampler
        result.emissiveTexture  = emissiveTexture
        result.emissiveSampler  = emissiveSampler
        return result
    }
}

// The scene that rays are traced against: a bottom level acceleration structure per primitive
// the renderer uploaded, and a top level built each frame from the instances of a render world,
// with the tables hit shading reads.
//
// Its bookkeeping is plain data: [[RayTracingScene.gather]] lists the instances of the top level
// and their records from a world, in slot order, one per traced primitive of each live instance.
// A primitive of a transparent material is not traced, so indirect light passes through glass; a
// masked one is traced without the opaque flag, so rays read its alpha. Deformed instances are
// traced in their rest pose. Passes that trace rays (probe updates, path tracing) read the top
// level and the tables through descriptors.
#[Swag.NoCopy]
struct RayTracingScene
{
    primitives: Array!{RayPrimitive}           // One per primitive of the renderer.
    materials:  Array!{RayMaterialRecord}      // One per material of the renderer.
    instances:  Array!{RayInstance}            // Instances of the top level of the frame.
    records:    Array!{RayInstanceRecord}      // Record of each instance, indexed like `instances`.
}

impl RayTracingScene
{
    // Lists the instances of the top level of `world`, with their records.
    //
    // Instances placing a mesh whose primitives the scene does not know are skipped.
    mtd gather(world: *const RenderWorld)
    {
        .instances.clear()
        .records.clear()
        for slot in world.slotCount()
        {
            let mesh = world.meshes[slot]
            if mesh == NoMesh or mesh + 1 >= world.meshFirst.count
            {
                continue
            }

            for primitive in world.meshFirst[mesh] until world.meshFirst[mesh + 1]
            {
                if primitive >= .primitives.count or not .primitives[primitive].traced
                {
                    continue
                }

                let traced = ref .primitives[primitive]
                .instances.add(RayInstance{world.transforms[slot], primitive, world.mirrored[slot]})
                .records.add(RayInstanceRecord{vertices: traced.vertices.index, indices: traced.indices.index, material: traced.material})
            }
        }
    }

    // Returns the bytes of the instance records of the frame.
    mtd const recordBytes()->[..] const u8
    {
        return Swag.makeSlice(cast([*] const u8, .records.toSlice().buffer), .records.count * #sizeof(RayInstanceRecord))
    }

    // Returns the bytes of the material table.
    mtd const materialBytes()->[..] const u8
    {
        return Swag.makeSlice(cast([*] const u8, .materials.toSlice().buffer), .materials.count * #sizeof(RayMaterialRecord))
    }
}
