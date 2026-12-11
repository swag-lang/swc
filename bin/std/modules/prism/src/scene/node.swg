#global public

using Core, Core.Math

// A mesh index that places nothing.
const NoMesh = Swag.U32.Max

// One element of the scene hierarchy, placed relative to its parent.
//
// The local transform scales, then rotates, then translates, unless `matrix` was given, in which
// case it replaces the three. Children are indices in [[Prism.Scene.nodes]].
struct Node
{
    public
    {
        name:        String                           // Name given by the source file, possibly empty.
        translation: Vector3                          // Offset from the parent origin.
        rotation:    Quaternion = Quaternion.Identity // Unit rotation relative to the parent.
        scale:       Vector3 = {1, 1, 1}              // Scale along the local axes.
        matrix:      Matrix4x4                        // Full local transform when `hasMatrix` is set.
        hasMatrix:   bool                             // Whether `matrix` replaces translation, rotation and scale.
        mesh:        u32 = NoMesh                     // Index in [[Prism.Scene.meshes]], or `NoMesh`.
        children:    Array!{u32}                      // Child node indices.
    }
}

impl Node
{
    // Returns the transform from this node's space to its parent's, for row vectors.
    mtd const localTransform()->Matrix4x4
    {
        if .hasMatrix
        {
            return .matrix
        }

        return Matrix4x4.createTRS(.translation, .rotation, .scale)
    }
}
