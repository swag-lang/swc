#global public

using Core, Core.Math

// Level of a ray tracing acceleration structure.
//
// A bottom level holds the triangles of meshes in their own space. A top level holds instances of
// bottom levels, each placed by a transform: it is what shaders trace rays against, through ray
// queries ([[Prism.DeviceFeatures.rayQuery]]).
enum AccelerationLevel
{
    Bottom     // Triangles of meshes, from vertex and index buffers.
    Top        // Instances of bottom levels, from an instance buffer.
}

// Triangles of one mesh part in a bottom level acceleration structure.
//
// The buffers carry the usage `AccelerationInput` and are in the `AccelerationInput` state when a
// build or an update reads them. Without an index buffer, every three vertices make a triangle.
// An opaque geometry never runs the any-hit logic of a ray query: a candidate triangle is
// committed as found, which is the fast path for alpha-tested surfaces that a tracer ignores.
struct AccelerationGeometry
{
    public
    {
        vertexBuffer: BufferHandle               // Positions, read from `vertexOffset`.
        vertexOffset: u64                        // Byte offset of the first position.
        vertexFormat: VertexFormat = .Float3     // Type of a position; only `Float3` is read by every device.
        vertexStride: u32 = 12                   // Bytes from one position to the next.
        vertexCount:  u32                        // Positions the indices reach.
        indexBuffer:  BufferHandle               // Indices of the triangles, or nothing.
        indexOffset:  u64                        // Byte offset of the first index.
        indexFormat:  IndexFormat = .U32         // Width of one index.
        indexCount:   u32                        // Indices, three per triangle; zero without an index buffer.
        opaque:       bool = true                // Whether hits are committed without any-hit logic.
    }
}

// Describes an acceleration structure created by [[Prism.IDevice.createAccelerationStructure]].
//
// The slice is copied by the call. The device keeps the geometries of a bottom level, or the
// instance buffer of a top level, and reads them at each [[Prism.CommandList.buildAccelerationStructure]]
// and [[Prism.CommandList.updateAccelerationStructure]]; their sizes are fixed at creation, their
// content may change between builds. The device owns the scratch memory of the builds. A structure
// created with `allowUpdate` can be updated in place, which refits it to moved vertices or
// instances faster than a build, at some cost in trace speed: the path of skinned meshes and of
// the top level of a scene whose objects move.
struct AccelerationStructureDesc
{
    public
    {
        level:           AccelerationLevel = .Bottom          // Bottom or top level.
        geometries:      [..] const AccelerationGeometry = []  // Triangles of a bottom level.
        instanceBuffer:  BufferHandle                         // Instances of a top level, [[Prism.AccelerationInstance]] records.
        instanceOffset:  u64                                  // Byte offset of the first instance, a multiple of 16.
        maxInstances:    u32                                  // Instances a top level holds at most.
        allowUpdate:     bool                                 // Whether it can be updated in place.
        preferFastBuild: bool                                 // Whether to build fast rather than trace fast, for structures rebuilt every frame.
    }
}

// Flags of one instance of a top level acceleration structure.
#[Swag.EnumFlags]
enum AccelerationInstanceFlags
{
    None = 0           // No flag.
    CullDisable        // Both faces of its triangles are hit, whatever the ray query culls.
    FlipFacing         // Its clockwise triangles face forward, for a mirroring transform.
    ForceOpaque        // Every geometry is treated as opaque.
    ForceNoOpaque      // No geometry is treated as opaque.
}

// One instance of a top level acceleration structure, as the device reads it from the instance
// buffer: 64 bytes, the layout of Vulkan's `VkAccelerationStructureInstanceKHR` and of Direct3D
// 12's `D3D12_RAYTRACING_INSTANCE_DESC`.
//
// `transform` is the top three rows of the matrix that maps the instance to world space for
// column vectors, row after row. `customIndexMask` holds the custom index a ray query reports,
// [[Prism.AccelerationInstance.MaxCustomIndex]] at most, in its low 24 bits and the visibility
// mask in its high 8 bits; `offsetFlags` holds a hit group offset in its low 24 bits, zero for
// ray queries, and [[Prism.AccelerationInstanceFlags]] in its high 8 bits. `structure` is the
// address of a bottom level from [[Prism.IDevice.accelerationStructureAddress]].
struct AccelerationInstance
{
    public
    {
        transform:       [12] f32     // Rows of the object to world transform, three by four.
        customIndexMask: u32          // Custom index and visibility mask.
        offsetFlags:     u32          // Hit group offset and flags.
        structure:       u64          // Address of the bottom level instanced.
    }
}

impl AccelerationInstance
{
    // Largest custom index an instance holds.
    const MaxCustomIndex = 0xFFFFFF_u32

    // Returns an instance of the bottom level at address `structure`, placed by `transform`.
    //
    // `transform` maps the instance to world space for row vectors, as every [[Core.Math.Matrix4x4]]
    // of Prism does; its last column is ignored. Shaders read `customIndex` back from the hits of
    // the instance, and a ray query sees it when the ray's cull mask shares a bit with `mask`.
    func from(transform: Matrix4x4, structure: u64, customIndex: u32 = 0, mask: u8 = 0xFF, flags: AccelerationInstanceFlags = .None)->AccelerationInstance
    {
        Swag.assert(customIndex <= MaxCustomIndex, "the custom index of an instance takes 24 bits")
        var result: AccelerationInstance
        for row in 3
        {
            for column in 4
            {
                result.transform[row * 4 + column] = transform.m[column, row]
            }
        }

        result.customIndexMask = customIndex | (cast(u32, mask) << 24)
        result.offsetFlags     = cast(u32, flags) << 24
        result.structure       = structure
        return result
    }
}
