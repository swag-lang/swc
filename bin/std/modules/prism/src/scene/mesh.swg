#global public

using Core, Core.Math

// A material index that selects the default material.
const NoMaterial = Swag.U32.Max

// One indexed triangle list drawn with one material.
//
// Every attribute array is empty or holds one element per vertex. `positions` is never empty in
// an imported scene. Missing normals are computed by the renderer from the faces, and missing
// tangents from the faces and texture coordinates. As in glTF, the bitangent of a vertex is the
// cross product of its normal and tangent, multiplied by the tangent's W.
struct Primitive
{
    public
    {
        positions: Array!{Vector3}      // Vertex positions in the node's local space.
        normals:   Array!{Vector3}      // Unit vertex normals, or empty.
        tangents:  Array!{Vector4}      // Unit tangents in XYZ and a bitangent sign of 1 or -1 in W, or empty.
        texCoords: Array!{Vector2}      // First texture coordinate set, or empty.
        indices:   Array!{u32}          // Three vertex indices per triangle.
        material:  u32 = NoMaterial     // Index in [[Prism.Scene.materials]], or `NoMaterial`.
    }
}

impl Primitive
{
    // Returns the number of triangles.
    mtd const triangleCount()->u64 => .indices.count / 3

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
