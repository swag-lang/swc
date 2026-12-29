#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Reads the camera `prim`, whose node has the transform `world` to world space.
//
// Both cameras look along -Z with Y up. USD gives the focal length and the apertures in tenths of a
// scene unit, and clips in scene units; the distances of a scene camera ignore the scale of its
// node, so they are brought to world space here.
func readCamera(builder: *const SceneBuilder, prim: u32, world: Affine)->Camera
{
    let element = ref builder.stage.prims[prim]
    let code    = builder.timeStart
    let kind    = element.tokenAt("projection", code, "perspective") == "orthographic" ? CameraKind.Orthographic : .Perspective
    var result: #returntype = cameraAt(element, world, code, kind)
    result.name = builder.nameOf(prim)
    return result
}

// Returns the values the camera `element` has at `code`. Its projection is always `kind`, which
// does not change in time in a scene.
func cameraAt(element: *const Prim, world: Affine, code: f64, kind: CameraKind)->Camera
{
    const Tenth = 0.1_f64
    let width  = Math.abs(element.numberAt("horizontalAperture", code, 20.955))
    let height = Math.abs(element.numberAt("verticalAperture", code, 15.2908))
    let focal  = Math.abs(element.numberAt("focalLength", code, 50))
    var result: #returntype
    result.kind = kind
    if kind == .Orthographic
    {
        result.xMagnify = cast(f32, width * Tenth * 0.5 * world.axisScale(0))
        result.yMagnify = cast(f32, height * Tenth * 0.5 * world.axisScale(1))
    }
    else if focal > 0 and width > 0 and height > 0
    {
        result.verticalFov = Angle.fromRadians(cast(f32, 2 * Math.atan(height / (2 * focal))))
        result.aspect      = cast(f32, width / height)
    }

    // An offset moves the film, whose place gives what the image shows.
    if width > 0 and height > 0
    {
        result.xShift = cast(f32, element.numberAt("horizontalApertureOffset", code, 0) / (width / 2))
        result.yShift = cast(f32, element.numberAt("verticalApertureOffset", code, 0) / (height / 2))
    }

    // The defaults are the ones of the schema.
    var near = 1_f64
    var far  = 1_000_000_f64
    if let property = element.property("clippingRange")
    {
        let range = property.numbersAt(code)
        if range.count == 2 and Math.isFinite(range[0]) and range[1] > range[0]
        {
            near = range[0]
            far  = range[1]
        }
    }

    // A depth buffer needs a near plane in front of a perspective camera.
    let depthScale = world.axisScale(2)
    let nearPlane  = cast(f32, near * depthScale)
    let farPlane   = cast(f32, far * depthScale)
    if nearPlane > 0 and Math.isFinite(nearPlane)
    {
        result.nearPlane = nearPlane
    }

    if farPlane > result.nearPlane and Math.isFinite(farPlane)
    {
        result.farPlane = farPlane
    }
    else if result.kind == .Orthographic
    {
        result.farPlane = result.nearPlane + 1000
    }

    return result
}
