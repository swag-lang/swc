#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Builds a unit cube centered on the origin with one red material and no normals.
func redCube()->Prism.Scene
{
    var result: #returntype
    var primitive: Prism.Primitive
    for corner in 8
    {
        primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    // Two counter-clockwise triangles per face, seen from outside.
    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    primitive.indices.add(faces)
    primitive.material = 0

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}, metallic: 0, roughness: 0.5})
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A framed cube covers the center of the target in its own color and leaves the corners clear.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect Prism.OglDevice.open()
    defer Prism.OglDevice.close(device)
    let gpu: Prism.IDevice = device

    let scene    = redCube()
    var renderer = expect Prism.Renderer.create(gpu)
    expect renderer.upload(ref scene)

    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(30)
    camera.pitch = Angle.fromDegrees(20)
    camera.fit(scene.bounds())

    let target = expect gpu.createTarget({width: 64, height: 48, samples: 4})
    expect renderer.render(ref scene, camera, target, 64 / 48.0, {0, 0, 0, 1})
    let image = expect gpu.readTarget(target)

    let center = image.pixelColor(32, 24)
    Swag.require(center.r > 60 and center.r > center.g * 2 and center.r > center.b * 2)
    Swag.require(image.pixelColor(1, 1).argb == Pixel.Argb.Black)
    gpu.destroyTarget(target)
}
