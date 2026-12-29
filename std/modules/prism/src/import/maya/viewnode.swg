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
    Ambient     // Lights the whole scene from every side; becomes the environment.
    Dome        // Arnold sky dome; becomes the environment.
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
    case "ambientLight", "AMBL":     return .Ambient
    case "aiSkyDomeLight":           return .Dome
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
            try .light.read(.kind, attribute, reader)
        }
    }

    mtd const buildCamera(name: string, meters: f32)->Camera fail
        => try .camera.build(name, meters)

    mtd const focalFov(focalMillimeters: f32)->f32
        => .camera.fovOf(focalMillimeters, .camera.apertureInches.y)

    // Returns the vertical field of view of an animated lens or film back, the other one at rest.
    mtd const fovOfFilm(focalMillimeters, apertureInches: maybe *const f64)->f32
    {
        let focal    = focalMillimeters ? cast(f32, deref focalMillimeters) : .camera.focalMillimeters
        let aperture = apertureInches ? cast(f32, deref apertureInches) : .camera.apertureInches.y
        return .camera.fovOf(focal, aperture)
    }

    // Halves of the view that a shift by `inches` of film moves, along U for `axis` 0.
    mtd const filmShift(inches: f32, axis: u32)->f32
    {
        let aperture = axis == 0 ? .camera.apertureInches.x * .camera.squeeze : .camera.apertureInches.y
        return inches / (aperture * .camera.scale / 2)
    }

    mtd const orthoMagnify(width, meters: f32)->f32 => width * meters / 2

    mtd const orthoAspect()->f32 => .camera.apertureInches.x * .camera.squeeze / .camera.apertureInches.y

    mtd const restIntensity()->f32 => Math.max(.light.intensity, 0)

    mtd const restExposure()->f32 => .light.exposure

    mtd const restColor()->Vector3 => .light.color

    mtd const restCone()->f32 => .light.cone

    mtd const restPenumbra()->f32 => .light.penumbra

    // Radiance in nits that an ambient or dome light adds from every direction.
    mtd const radiance()->Vector3
        => .light.color * (Math.max(.light.intensity, 0) * Math.pow(2_f32, .light.exposure))

    // Names what an ambient, dome or punctual light asks for and the scene cannot hold.
    mtd const publishNotes(scene: *Scene)
        where ends scene.ignoredExtensions
    {
        if .kind == .Ambient
        {
            scene.noteIgnored("Maya ambient light as a uniform environment, which reflections also see")
            if .light.ambientShade != 0
            {
                scene.noteIgnored("Maya ambient light shading")
            }
        }

        // Prism lights a point with the inverse square of its distance.
        if (.kind == .Point or .kind == .Spot) and .light.decay != 2
        {
            scene.noteIgnored("Maya light decay other than quadratic")
        }
    }

    mtd const buildLight(name: string, degrees: f32)->Light
    {
        let level  = Math.max(.light.intensity, 0) * Math.pow(2_f32, .light.exposure)
        var result = Light{name: name, color: .light.color, intensity: level}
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
            let cones = coneAngles(.light.cone, .light.penumbra, degrees)
            result.outerConeAngle = Angle.fromDegrees(cones.outer)
            result.innerConeAngle = Angle.fromDegrees(cones.inner)

        default:
            break
        }

        return result
    }
}

// Maya stores an opening angle and a signed penumbra around its half angle. Returns degrees.
func coneAngles(cone, penumbraAngle, degrees: f32)->struct {inner, outer: f32}
{
    let half     = Math.clamp(cone >= 0 ? cone * degrees / 2 : 20, 0.01, 89.9)
    let penumbra = penumbraAngle * degrees
    let outer    = Math.clamp(half + Math.max(penumbra, 0), half, 89.9)
    return {Math.clamp(half + Math.min(penumbra, 0), 0, outer), outer}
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
    fit:              s64             // Film gate fit: fill, horizontal, vertical or overscan.
    squeeze:          f32     = 1     // Width stretch of an anamorphic lens.
    scale:            f32     = 1     // Camera scale, which widens the view.
    exposure:         f32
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
        case "ff", "filmFit":                 .fit = try reader.integer()
        case "lsr", "lensSqueezeRatio":       .squeeze = try reader.number()
        case "cs", "cameraScale":             .scale = try reader.number()
        case "ai_exposure", "aiExposure":     .exposure = try reader.number()
        default: try reader.skipArguments()
        }
    }

    mtd const fovOf(focalMillimeters, verticalInches: f32)->f32
    {
        let aperture = cast(f64, verticalInches) * .scale * 25.4_f64
        let slope    = aperture / (2 * cast(f64, Math.max(focalMillimeters, 1e-5)))
        let fov      = cast(f32, 2 * Math.atan(slope))
        return Math.clamp(fov, 1e-5, Math.ConstF32.Pi - 1e-5)
    }

    mtd const build(name: string, meters: f32)->Camera fail
    {
        let aperture = Vector2{.apertureInches.x * .squeeze, .apertureInches.y} * .scale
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

            result.verticalFov = Angle.fromRadians(.fovOf(.focalMillimeters, .apertureInches.y))

            // A vertical fit keeps the field of view and lets the width follow the viewport.
            if .fit == 2
            {
                result.aspect = 0
            }
        }

        result.metering.compensation = .exposure

        return result
    }
}

private struct LightAttributes
{
    color:        Vector3 = {1, 1, 1}
    intensity:    f32     = 1
    cone:         f32     = -1
    penumbra:     f32
    exposure:     f32     // Arnold exposure, in stops.
    decay:        s64     // Falloff with distance: none, linear, quadratic or cubic.
    ambientShade: f32     = 0.45     // Share of an ambient light that shades by direction.
}

private impl LightAttributes
{
    mtd read!{T}(kind: ViewKind, name: string, reader: *T) fail
    {
        // The Arnold dome names its color and intensity as its plug-in does.
        if kind == .Dome and (name == "sc" or name == "i")
        {
            if name == "sc"
            {
                .color = try reader.vector3()
            }
            else
            {
                .intensity = try reader.number()
            }

            return
        }

        switch name
        {
        case "cl", "color":         .color = try reader.vector3()
        case "cr", "colorR":        .color.x = try reader.number()
        case "cg", "colorG":        .color.y = try reader.number()
        case "cb", "colorB":        .color.z = try reader.number()
        case "ai_exposure", "aiExposure", "exposure": .exposure = try reader.number()
        case "de", "decayRate":     .decay = try reader.integer()
        case "as", "ambientShade":  .ambientShade = try reader.number()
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
