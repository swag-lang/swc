#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

// Ten centimeters is Unreal's default. Reduce it as the orbit target approaches the eye.
func previewNearClip(distance: f32)->f32 => Math.min(0.1_f32, distance * 0.5)

func isMapCamera(kind: string)->bool => kind == "CameraComponent" or kind == "CineCameraComponent"

func readMapCamera(package: *const Package, object: ObjectExport)->Prism.Camera fail
{
    var camera      = Prism.Camera{name: String.from(package.name(object.nameIndex))}
    let cinematic   = package.className(object) == "CineCameraComponent"
    var constrained = cinematic
    if object.outer > 0 and cast(u64, object.outer) <= package.exports.count
    {
        let owner = package.exports[cast(u64, object.outer - 1)]
        let ownerClass = package.className(owner)
        if ownerClass == "CameraActor" or ownerClass == "CineCameraActor"
        {
            camera.name = try cameraActorLabel(package, owner)
            constrained = true
        }
    }

    var horizontalFov = 90_f32
    var cineFov       = 0_f32
    var aspect        = 16_f32 / 9
    var orthoWidth    = 512_f32
    var orthoNear     = 0_f32
    var orthoFar      = 2097152_f32
    var reader        = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "FieldOfView":
            horizontalFov = try value.float32()

        case "CurrentHorizontalFOV":
            if cinematic
            {
                cineFov = try value.float32()
            }

        case "AspectRatio":
            aspect = try value.float32()

        case "bConstrainAspectRatio":
            constrained = property.truth

        case "OrthoWidth":
            orthoWidth = try value.float32()

        case "OrthoNearClipPlane":
            orthoNear = try value.float32()

        case "OrthoFarClipPlane":
            orthoFar = try value.float32()

        case "ProjectionMode":
            if property.data.count == 1
            {
                camera.kind = (try value.number!{u8}()) == 1 ? .Orthographic : .Perspective
            }
            else
            {
                let mode = package.name(try package.readName(ref value))
                if mode == "ECameraProjectionMode::Orthographic" or mode == "Orthographic"
                {
                    camera.kind = .Orthographic
                }
            }

        default:
            break
        }
    }

    if not Math.isFinite(aspect) or aspect <= 0
    {
        fail InvalidFormatError{"Invalid Unreal camera aspect ratio."}
    }

    if camera.kind == .Orthographic
    {
        camera.xMagnify  = orthoWidth * 0.005
        camera.yMagnify  = camera.xMagnify / aspect
        camera.nearPlane = orthoNear * 0.01
        camera.farPlane  = orthoFar * 0.01
        if not (camera.xMagnify > 0 and camera.yMagnify > 0 and camera.farPlane > camera.nearPlane) or
           not Math.isFinite(camera.xMagnify) or
           not Math.isFinite(camera.yMagnify) or
           not Math.isFinite(camera.nearPlane) or
           not Math.isFinite(camera.farPlane)
        {
            fail InvalidFormatError{"Invalid Unreal orthographic camera dimensions or clipping planes."}
        }
    }
    else
    {
        // The cinematic component saves the horizontal angle calculated by its lens.
        let fov = cinematic and cineFov > 0 and cineFov < 180 ? cineFov : horizontalFov
        let halfHorizontal = Angle.fromDegrees(fov * 0.5).radians
        let halfVertical   = Math.atan(Math.tan(halfHorizontal) / aspect)
        if not (halfHorizontal > 0 and
                halfHorizontal < Math.ConstF32.Pi / 2 and
                halfVertical > 0 and
                halfVertical < Math.ConstF32.Pi / 2)
        {
            fail InvalidFormatError{"Invalid Unreal camera field of view."}
        }

        camera.verticalFov = Angle.fromRadians(2 * halfVertical)
        camera.aspect      = constrained ? aspect : 0
    }

    return #move camera
}

func attachMapCamera(scene: *Prism.Scene, component: u32, camera: #move Prism.Camera)
{
    // Unreal cameras face +X. Use a child to adapt the axes without rotating attached components.
    var node = Prism.Node{name: camera.name, camera: cast(u32, scene.cameras.count),
                          rotation: Quaternion.fromAxisAngle({0, 1, 0}, -Math.ConstF32.Pi / 2)}
    scene.nodes[component].children.add(cast(u32, scene.nodes.count))
    scene.nodes.add(#move node)
    scene.cameras.add(#move camera)
}

private func cameraActorLabel(package: *const Package, owner: ObjectExport)->String fail
{
    var reader = try package.objectData(owner)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        if package.name(property.nameIndex) == "ActorLabel" and package.name(property.typeIndex) == "StrProperty"
        {
            var value = Archive{bytes: property.data}
            let label = try value.text()
            if not label.isEmpty()
            {
                return label
            }
        }
    }

    return String.from(package.name(owner.nameIndex))
}
