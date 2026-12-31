#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

#test
{
    var scene: Scene
    var part: Primitive
    part.positions.add([Vector3{}, {1, 0, 0}, {0, 1, 0}])
    part.indices.add([0_u32, 1, 2])
    var mesh: Mesh
    mesh.primitives.add(#move part)
    scene.meshes.add(#move mesh)
    for index in 4096
    {
        scene.nodes.add(Node{mesh: 0, translation: {cast(f32, index), 0, 0}})
        scene.roots.add(cast(u32, index))
    }

    scene.nodes.add(Node{mesh: 0, translation: {-100, 0, 0}})
    let initial = scene.bounds()
    Swag.require(initial.min == Vector3{} and initial.max == Vector3{4096, 1, 0})

    // A later query must see edits to the source mesh.
    scene.meshes[0].primitives[0].positions[1].x = 5
    Swag.require(scene.bounds().max == Vector3{4100, 1, 0})
}

// The box of a scene covers every placement, however many a node holds, and leaves out the nodes
// that no root reaches.
#test
{
    const Count = 10_000_u64
    var scene: Scene
    var mesh:  Mesh
    var cube:  Primitive
    cube.positions.add([Vector3{-1, -1, -1}, Vector3{1, 1, 1}])
    mesh.primitives.add(#move cube)
    scene.meshes.add(#move mesh)

    // The farthest placement on each side sits in another part of the list.
    var node = Node{mesh: 0, translation: {100, 0, 0}, scale: {2, 2, 2}}
    node.instances.resize(Count)
    for ref instance, index in node.instances
    {
        deref instance = Transform3.Identity
        instance.position = {cast(f32, index % 7), 0, 0}
    }

    node.instances[3].position = {0, -50, 0}
    node.instances[5000].position = {0, 0, 80}
    node.instances[Count - 1].position = {40, 0, 0}
    scene.nodes.add(#move node)
    scene.nodes.add({mesh: 0, translation: {-7, 0, 0}})
    scene.nodes.add({mesh: 0, translation: {9000, 0, 0}})
    scene.roots.add([0_u32, 1])

    let bounds = scene.bounds()
    Swag.require(bounds.min == {-8, -102, -2})
    Swag.require(bounds.max == {182, 2, 162})
}
