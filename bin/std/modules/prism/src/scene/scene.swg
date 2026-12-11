#global public

using Core, Core.Math

// A complete 3D scene: a node hierarchy, the meshes it places, their materials and images.
//
// The scene owns all its data and holds no GPU resource; a [[Prism.Renderer]] uploads what it
// draws. Indices between arrays are validated by importers, so a renderer can trust them.
struct Scene
{
    public
    {
        nodes:     Array!{Node}           // Every node, referenced by index.
        roots:     Array!{u32}            // Nodes without a parent, drawn in this order.
        meshes:    Array!{Mesh}           // Geometry placed by nodes.
        materials: Array!{Material}       // Surfaces used by primitives.
        images:    Array!{Pixel.Image}    // Decoded texture images used by materials.
    }
}

impl Scene
{
    // Returns the transform of every node to world space, indexed like `nodes`.
    //
    // A node that no root reaches keeps the identity.
    mtd const worldTransforms()->Array!{Matrix4x4}
    {
        var result: #returntype
        result.resize(.nodes.count)
        for ref transform in result
        {
            transform.setIdentity()
        }

        func visit(scene: *const Scene, transforms: *Array!{Matrix4x4}, index: u32, parent: Matrix4x4)
        {
            let node  = ref scene.nodes[index]
            let world = node.localTransform().multiplied(parent)
            transforms[index] = world
            for child in node.children
            {
                visit(scene, transforms, child, world)
            }
        }

        for root in .roots
        {
            visit(me, ref result, root, Matrix4x4.createIdentity())
        }

        return result
    }

    // Reports, for every node, whether a root reaches it. Only those nodes are drawn.
    internal mtd const reachedNodes()->Array!{bool}
    {
        var result: #returntype
        result.resize(.nodes.count)
        var pending: Array!{u32}
        pending.add(.roots.toSlice())
        while not pending.isEmpty()
        {
            let index = pending.popBack()
            result[index] = true
            pending.add(.nodes[index].children.toSlice())
        }

        return result
    }

    // Returns the world-space box of every mesh the hierarchy places.
    mtd const bounds()->Bounds
    {
        var result: #returntype
        let transforms = .worldTransforms()
        let reached    = .reachedNodes()
        for node, index in .nodes where node.mesh != NoMesh and reached[index]
        {
            result.add(.meshes[node.mesh].bounds().transformed(transforms[index]))
        }

        return result
    }

    // Returns the number of triangles drawn, counting a mesh once per node that places it.
    mtd const triangleCount()->u64
    {
        var result: u64
        let reached = .reachedNodes()
        for node, index in .nodes where node.mesh != NoMesh and reached[index]
        {
            for primitive in .meshes[node.mesh].primitives
            {
                result += primitive.triangleCount()
            }
        }

        return result
    }
}
