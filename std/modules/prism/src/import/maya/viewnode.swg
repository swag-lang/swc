#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

enum ViewKind
{
    None
    Camera
    Directional
    Point
    Spot
    Area
}

func viewKind(kind: string)->ViewKind
{
    switch kind
    {
    case "camera", "DCAM":           return .Camera
    case "directionalLight", "DIRL": return .Directional
    case "pointLight", "POIL":       return .Point
    case "spotLight", "SPTL":        return .Spot
    case "areaLight", "AREL":        return .Area
    default: return .None
    }
}

struct ViewNode
{
    kind: ViewKind

    private
    {
        camera: CameraAttributes
        light:  LightAttributes
    }
}

impl ViewNode
{
    mtd read!{T}(name: string, reader: *T) fail
    {
        let attribute = name.count != 0 and name[0] == '.' ? name[1 until] : name
        if .kind == .Camera
        {
            try .camera.read(attribute, reader)
        }
        else
        {
            try .light.read(attribute, reader)
        }
    }

    mtd const buildCamera(name: string, meters: f32)->Camera fail
        => try .camera.build(name, meters)

    mtd const focalFov(focalMillimeters: f32)->f32
        => .camera.fovOf(focalMillimeters)

    mtd const buildLight(name: string, degrees: f32)->Light
    {
        var result = Light{name: name, color: .light.color, intensity: Math.max(.light.intensity, 0)}
        switch .kind
        {
        case .Directional:
            result.kind = .Directional

        case .Point:
            result.kind = .Point

        case .Area:
            result.kind = .Rect

        case .Spot:
            result.kind = .Spot

            // Maya stores an opening angle and a signed penumbra around its half angle.
            let half     = Math.clamp(.light.cone >= 0 ? .light.cone * degrees / 2 : 20, 0.01, 89.9)
            let penumbra = .light.penumbra * degrees
            let outer    = Math.clamp(half + Math.max(penumbra, 0), half, 89.9)
            let inner    = Math.clamp(half + Math.min(penumbra, 0), 0, outer)
            result.outerConeAngle = Angle.fromDegrees(outer)
            result.innerConeAngle = Angle.fromDegrees(inner)

        default:
            break
        }

        return result
    }
}

private struct CameraAttributes
{
    focalMillimeters: f32     = 35
    apertureInches:   Vector2 = {1.41732, 0.94488}
    offsetInches:     Vector2
    nearClip:         f32     = -1
    farClip:          f32     = -1
    orthoWidth:       f32     = -1
    orthographic:     bool
}

private impl CameraAttributes
{
    mtd read!{T}(name: string, reader: *T) fail
    {
        switch name
        {
        case "fl", "focalLength":             .focalMillimeters = try reader.number()
        case "cap", "cameraAperture":         .apertureInches = {try reader.number(), try reader.number()}
        case "hfa", "horizontalFilmAperture": .apertureInches.x = try reader.number()
        case "vfa", "verticalFilmAperture":   .apertureInches.y = try reader.number()
        case "fio", "filmOffset":             .offsetInches = {try reader.number(), try reader.number()}
        case "hfo", "horizontalFilmOffset":   .offsetInches.x = try reader.number()
        case "vfo", "verticalFilmOffset":     .offsetInches.y = try reader.number()
        case "ncp", "nearClipPlane":          .nearClip = try reader.number()
        case "fcp", "farClipPlane":           .farClip = try reader.number()
        case "ow", "orthographicWidth":       .orthoWidth = try reader.number()
        case "o", "orthographic":             .orthographic = try reader.boolean()
        default: try reader.skipArguments()
        }
    }

    mtd const fovOf(focalMillimeters: f32)->f32
    {
        let aperture = cast(f64, .apertureInches.y) * 25.4_f64
        let slope    = aperture / (2 * cast(f64, Math.max(focalMillimeters, 1e-5)))
        let fov      = cast(f32, 2 * Math.atan(slope))
        return Math.clamp(fov, 1e-5, Math.ConstF32.Pi - 1e-5)
    }

    mtd const build(name: string, meters: f32)->Camera fail
    {
        let aperture = .apertureInches
        if aperture.x <= 0 or aperture.y <= 0
        {
            fail InvalidFormatError{"Maya camera film aperture must have a positive width and height"}
        }

        var result = Camera{name: name,
                            aspect: aperture.x / aperture.y,
                            xShift: .offsetInches.x / (aperture.x / 2),
                            yShift: .offsetInches.y / (aperture.y / 2)}
        result.nearPlane = .nearClip > 0 ? .nearClip * meters : 0.001
        result.farPlane  = .farClip > 0 ? .farClip * meters : 100
        if not Math.isFinite(result.aspect) or
           not Math.isFinite(result.xShift) or
           not Math.isFinite(result.yShift) or
           not Math.isFinite(result.nearPlane) or
           not Math.isFinite(result.farPlane) or
           result.aspect <= 0 or
           result.nearPlane <= 0 or
           result.farPlane <= result.nearPlane
        {
            fail InvalidFormatError{"Maya camera has invalid film or clipping planes"}
        }

        if .orthographic
        {
            result.kind     = .Orthographic
            result.xMagnify = .orthoWidth > 0 ? .orthoWidth * meters / 2 : 0.15
            result.yMagnify = result.xMagnify / result.aspect
            if not Math.isFinite(result.xMagnify) or
               not Math.isFinite(result.yMagnify) or
               result.xMagnify <= 0 or
               result.yMagnify <= 0
            {
                fail InvalidFormatError{"Maya camera has an invalid orthographic width"}
            }
        }
        else
        {
            if .focalMillimeters <= 0
            {
                fail InvalidFormatError{"Maya camera focal length must be positive"}
            }

            result.verticalFov = Angle.fromRadians(.fovOf(.focalMillimeters))
        }

        return result
    }
}

private struct LightAttributes
{
    color:     Vector3 = {1, 1, 1}
    intensity: f32     = 1
    cone:      f32     = -1
    penumbra:  f32
}

private impl LightAttributes
{
    mtd read!{T}(name: string, reader: *T) fail
    {
        switch name
        {
        case "cl", "color":         .color = try reader.vector3()
        case "in", "intensity":     .intensity = try reader.number()
        case "ca", "coneAngle":     .cone = try reader.number()
        case "pa", "penumbraAngle": .penumbra = try reader.number()
        default: try reader.skipArguments()
        }
    }
}

func sizeAreaLights(scene: *Scene, nodes: [..] const u32, meters: f32) fail
{
    if not nodes.count
    {
        return
    }

    let transforms = scene.worldTransforms()
    for node in nodes
    {
        let matrix = ref transforms[node]
        let light  = ref scene.lights[scene.nodes[node].light]
        let width  = matrix.transformDirection(Vector3.UnitX).length() * (2 * meters)
        let height = matrix.transformDirection(Vector3.UnitY).length() * (2 * meters)
        if not Math.isFinite(width) or not Math.isFinite(height)
        {
            fail InvalidFormatError{"Maya area light dimensions exceed the finite range"}
        }

        light.width  = Math.max(width, 1e-4)
        light.height = Math.max(height, 1e-4)
    }
}
