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
