#global #[Swag.StrictSafety]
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

#test
{
    var package: Package
    for name in ["None", "CineCameraComponent", "CineCameraActor", "FieldOfView",
                 "CurrentHorizontalFOV", "AspectRatio", "FloatProperty"]
    {
        package.names.add(String.from(name))
    }

    package.imports.add(ObjectImport{nameIndex: 1})
    package.imports.add(ObjectImport{nameIndex: 2})
    package.data.addLittleEndian(0_u64)
    package.exports.add({classIndex: -2, nameIndex: 2, size: package.data.count})
    let offset = package.data.count
    for value, index in [90_f32, 60, 2]
    {
        for word in [cast(u32, index + 3), 0, 6, 0, 4, 0]
        {
            package.data.addLittleEndian(word)
        }

        package.data.add(0)
        package.data.addLittleEndian(cast #bit(u32, value))
    }

    package.data.addLittleEndian(0_u64)
    let object = ObjectExport{classIndex: -1, outer: 1, nameIndex: 1, offset: offset, size: package.data.count - offset}
    Swag.require(isMapCamera(package.className(object)))
    let camera = expect readMapCamera(ref package, object)
    Swag.require(camera.name == "CineCameraActor" and camera.aspect == 2)
    Swag.require(Math.abs(camera.verticalFov.toDegrees() - 32.20423) < 0.001)
}

#test
{
    var package: Package
    for name in ["None", "CineCameraComponent", "Filmback", "StructProperty",
                 "CameraFilmbackSettings", "SensorWidth", "SensorHeight", "CurrentFocalLength", "FloatProperty"]
    {
        package.names.add(String.from(name))
    }

    package.imports.add(ObjectImport{nameIndex: 1})
    var filmback: Array!{u8}
    for size, index in [36_f32, 24]
    {
        for word in [cast(u32, index + 5), 0, 8, 0, 4, 0]
        {
            filmback.addLittleEndian(word)
        }

        filmback.add(0)
        filmback.addLittleEndian(cast #bit(u32, size))
    }

    filmback.addLittleEndian(0_u64)
    for word in [2_u32, 0, 3, 0, cast(u32, filmback.count), 0, 4, 0, 0, 0, 0, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.add(filmback.toSlice())
    for word in [7_u32, 0, 8, 0, 4, 0]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(0)
    package.data.addLittleEndian(cast #bit(u32, 24_f32))
    package.data.addLittleEndian(0_u64)

    let camera = expect readMapCamera(ref package, {classIndex: -1, nameIndex: 1, size: package.data.count})
    Swag.require(camera.aspect == 1.5)
    Swag.require(Math.abs(camera.verticalFov.toDegrees() - 53.1301) < 0.001)
}

#test
{
    var camera = Prism.OrbitCamera{sceneRadius: 1500, distance: 5}
    Swag.require(camera.depthRange().nearPlane > 2)
    camera.nearClip = previewNearClip(camera.distance)
    Swag.require(camera.depthRange().nearPlane == 0.1 and camera.depthRange().farPlane == 3005)
    Swag.require(previewNearClip(0.04) == 0.02)
}

// A level opens on the camera that its actor activates for the first player, not on another player's.
#test
{
    for value in ["EAutoReceiveInput::Player0", "EAutoReceiveInput::Player1"]
    {
        var package: Package
        for name in ["None", "CameraComponent", "AutoActivateForPlayer", "ByteProperty", "EAutoReceiveInput", value]
        {
            package.names.add(String.from(name))
        }

        for word in [2_u32, 0, 3, 0, 8, 0, 4, 0]
        {
            package.data.addLittleEndian(word)
        }

        package.data.add(0)
        package.data.addLittleEndian(5_u64)
        package.data.addLittleEndian(0_u64)
        package.exports.add({nameIndex: 1, size: package.data.count})
        Swag.require((expect activatesForFirstPlayer(ref package, {outer: 1, nameIndex: 1})) == (value == "EAutoReceiveInput::Player0"))
        Swag.require(not expect activatesForFirstPlayer(ref package, {nameIndex: 1}))
    }
}
