#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A view renders on its own thread and returns frames of the requested size.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let view = expect Prism.View.open()
    defer Prism.View.close(view)

    var scene: Prism.Scene
    var primitive: Prism.Primitive
    let corners: [3] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {0, 1, 0}]
    let triangle: [3] u32    = [0, 1, 2]
    primitive.positions.add(corners)
    primitive.indices.add(triangle)
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: 0})
    scene.roots.add(0)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)

    let frame = expect view.render(camera, 40, 30, {0, 0, 0, 1})
    Swag.require(frame.width == 40 and frame.height == 30)
    Swag.require(frame.pixelColor(20, 15).argb != Pixel.Argb.Black)
    Swag.require(frame.pixelColor(1, 1).argb == Pixel.Argb.Black)
    Swag.require(view.takeFrame().width == 0)
}
