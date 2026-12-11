#global public

using Core, Core.Math

// A material index that selects the default material.
const NoMaterial = Swag.U32.Max

// Selects the material of a primitive when a material variant is active, after the glTF
// `KHR_materials_variants` extension.
struct VariantMaterial
{
    public
    {
        variant:  u32     // Index in [[Prism.Scene.variants]].
        material: u32     // Index in [[Prism.Scene.materials]] used while `variant` is active.
    }
}

// One indexed triangle list drawn with one material.
//
// Every attribute array is empty or holds one element per vertex. `positions` is never empty in
// an imported scene. `texCoordSets` holds one array per texture coordinate set, indexed like the
// `texCoord` of a [[Prism.TextureRef]]; a set that no material reads can be left empty.
//
// Attributes are stored as 32-bit floats whatever their encoding in the source file: quantized
// attributes are decoded at import. Compact GPU vertex formats are a renderer decision, made
// when geometry is prepared for drawing or streaming, not a property of the scene.
//
// Missing normals are computed by the renderer from the faces, and missing tangents from the
// faces and texture coordinates. As in glTF, the bitangent of a vertex is the
// cross product of its normal and tangent, multiplied by the tangent's W.
struct Primitive
{
    public
    {
        positions:    Array!{Vector3}             // Vertex positions in the node's local space.
        normals:      Array!{Vector3}             // Unit vertex normals, or empty.
        tangents:     Array!{Vector4}             // Unit tangents in XYZ and a bitangent sign of 1 or -1 in W, or empty.
        texCoordSets: Array!{Array!{Vector2}}     // Texture coordinate sets, each empty or one per vertex.
        colors:       Array!{Vector4}             // Linear vertex colors that multiply the base color, or empty.
        indices:      Array!{u32}                 // Three vertex indices per triangle.
        material:     u32 = NoMaterial            // Index in [[Prism.Scene.materials]], or `NoMaterial`.
        variants:     Array!{VariantMaterial}     // Materials that replace `material` under a variant.
    }
}

impl Primitive
{
    // Returns the number of triangles.
    mtd const triangleCount()->u64 => .indices.count / 3

    // Returns the texture coordinates of set `set`, empty when the primitive has none.
    mtd const texCoords(set: u32 = 0)->[..] const Vector2
    {
        if set >= .texCoordSets.count
        {
            return []
        }

        return .texCoordSets[set].toSlice()
    }

    // Returns the material drawn while `variant` is active, `material` when no mapping names it.
    mtd const materialFor(variant: u32)->u32
    {
        for mapping in .variants where mapping.variant == variant
        {
            return mapping.material
        }

        return .material
    }

    // Returns the box of the vertex positions in local space.
    mtd const bounds()->Bounds
    {
        var result: #returntype
        for position in .positions
        {
            result.add(position)
        }

        return result
    }
}

// A named group of primitives that one or more nodes place in the scene.
struct Mesh
{
    public
    {
        name:       String               // Name given by the source file, possibly empty.
        primitives: Array!{Primitive}    // Parts of the mesh, one per material.
    }
}

impl Mesh
{
    // Returns the box of all primitives in local space.
    mtd const bounds()->Bounds
    {
        var result: #returntype
        for primitive in .primitives
        {
            result.add(primitive.bounds())
        }

        return result
    }
}
