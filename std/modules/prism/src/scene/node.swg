#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A mesh index that places nothing.
const NoMesh = Swag.U32.Max

// A placement without an authored indirect irradiance binding.
const NoBakedIrradiance = Swag.U32.Max

// One element of the scene hierarchy, placed relative to its parent.
//
// The local transform scales, then rotates, then translates, unless `matrix` was given, in which
// case it replaces the three. Children are indices in [[Prism.Scene.nodes]].
//
// A node with `instances` places its mesh once per instance and never at its own origin: each
// instance transform applies before the node's world transform, as the glTF
// `EXT_mesh_gpu_instancing` extension defines. Instances stay one compact list per node so a
// renderer can upload them as one instance buffer and draw them in one call, which open worlds
// with forests of repeated objects need. A hidden node hides its whole subtree.
struct Node
{
    internal sourceIndex: u32 = Swag.U32.Max     // The index in the imported asset before scene traversal.

    public
    {
        name:        String                     // Name given by the source file, possibly empty.
        translation: Vector3                    // Offset from the parent origin.
        rotation:    Quaternion = Quaternion.Identity     // Unit rotation relative to the parent.
        scale:       Vector3    = {1, 1, 1}     // Scale along the local axes.
        matrix:      Matrix4x4                  // Full local transform when `hasMatrix` is set.
        hasMatrix:   bool                       // Whether `matrix` replaces translation, rotation and scale.
        mesh:        u32        = NoMesh        // Index in [[Prism.Scene.meshes]], or `NoMesh`.
        light:       u32        = NoLight       // Index in [[Prism.Scene.lights]], or `NoLight`.
        camera:      u32        = NoCamera      // Index in [[Prism.Scene.cameras]], or `NoCamera`.
        skin:        u32        = NoSkin        // Index in [[Prism.Scene.skins]] deforming the mesh, or `NoSkin`.
        weights:     Array!{f32}                // Morph target weights of the mesh, or empty for [[Prism.Mesh.weights]].
        visible:     bool       = true          // Whether the node and its subtree are shown.
        children:    Array!{u32}                // Child node indices.
        instanceEndDistance: f32                // In a static single-camera view, hide instances whose centers are farther than this world distance. Zero keeps all distances.
        instances:   Array!{Transform3}         // Placements of the mesh relative to the node, or empty for one at the node.
        instanceRandom: Array!{f32}            // Material random values in source instance order. Missing entries read as zero.
        bakedIrradiance: u32 = NoBakedIrradiance     // Index in [[Prism.Scene.bakedIrradiance]] for the mesh placements of this node, or `NoBakedIrradiance`.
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

    // Returns the number of times the node places its mesh: one per instance, or one without.
    mtd const placementCount()->u64 => .instances.isEmpty() ? 1 : .instances.count
}
