#global private

using Core, Core.Math, Viewers.Model.Unreal

// Writes tagged UE4 properties for the standard camera component.
func cameraPackage(orthographic: bool)->Package
{
    var package: Package
    for name in ["None", "CameraComponent", "FieldOfView", "AspectRatio", "OrthoWidth",
                 "OrthoNearClipPlane", "OrthoFarClipPlane", "FloatProperty", "ProjectionMode",
                 "ByteProperty", "ECameraProjectionMode", "ECameraProjectionMode::Orthographic"]
    {
        package.names.add(String.from(name))
    }

    for value, index in [90_f32, 2, 400, -20, 2000]
    {
        let field = cast(u32, index + 2)
        for word in [field, 0, 7, 0, 4, 0]
        {
            package.data.addLittleEndian(word)
        }

        package.data.add(0)     // No property GUID.
        package.data.addLittleEndian(cast #bit(u32, value))
    }

    if orthographic
    {
        for word in [8_u32, 0, 9, 0, 8, 0, 10, 0]
        {
            package.data.addLittleEndian(word)
        }

        package.data.add(0)
        package.data.addLittleEndian(11_u64)
    }

    package.data.addLittleEndian(0_u64)
    package.exports.add({nameIndex: 1, size: package.data.count})
    return #move package
}

#test
{
    let package = cameraPackage(orthographic: false)
    var camera  = expect readMapCamera(ref package, package.exports[0])
    Swag.require(camera.kind == .Perspective)
    Swag.require(Math.abs(camera.verticalFov.toDegrees() - 53.1301) < 0.001)

    var scene: Prism.Scene
    scene.nodes.add({translation: {2, 3, 4}, rotation: unrealRotation({0, 90, 0})})
    scene.roots.add(0)
    attachMapCamera(ref scene, 0, #move camera)

    let summary = Prism.SceneSummary.of(ref scene)
    Swag.require(summary.cameras.items.count == 1)
    let view = ref summary.cameras.items[0].rest
    Swag.require((view.position() - Vector3{2, 3, 4}).length() < 1e-5)
    let direction = (view.target - view.position()).normalized()
    Swag.require((direction - Vector3{0, 0, 1}).length() < 1e-5)
}

#test
{
    let package = cameraPackage(orthographic: true)
    let camera  = expect readMapCamera(ref package, package.exports[0])
    Swag.require(camera.kind == .Orthographic)
    Swag.require(camera.xMagnify == 2 and camera.yMagnify == 1)
    Swag.require(Math.abs(camera.nearPlane + 0.2) < 1e-5 and camera.farPlane == 20)
}
