#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math, Core.Math.Geometry, Viewers.Model

// The pointer picks a transformed triangle, and the empty half of its box stays empty.
#test
{
    var scene: Prism.Scene
    let mesh = scene.meshes.emplaceInitAddress()
    let triangle = mesh.primitives.emplaceInitAddress()
    const positions: [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    triangle.positions.add(positions)
    triangle.indices.add([0_u32, 1, 2])
    scene.nodes.add({mesh: 0, translation: {0, 0, -6}, scale: {2, 2, 3}})
    scene.nodes.add({mesh: 0, translation: {0, 0, -3}, visible: false})
    scene.roots.add([0_u32, 1])

    let geometry = CursorGeometry.build(ref scene)
    let ray = Ray3{{0.25, 0.25, 0}, {0, 0, -1}}
    Swag.require(Math.abs(geometry.hitDistance(ray, 0.01, 20) - 6) < 1e-5)
    Swag.require(geometry.hitDistance(ray, 7, 20) == 20)
    let miss = Ray3{{1.5, 1.5, 0}, {0, 0, -1}}
    Swag.require(geometry.hitDistance(miss, 0.01, 20) == 20)
}
