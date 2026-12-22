#global namespace Usd

using Core, Core.Math

// Reads the light `prim`, whose node has the transform `world` to world space.
//
// UsdLux and the scene agree on where lights shine: along -Z for the distant, rect and disk lights,
// and around X for a tube. They differ in units. `intensity`, times two to the power `exposure`, is
// the luminance L of the surface in nits; with `normalize` it is first divided by the area of the
// surface in scene units, so that the size does not change the power.
//
// - A rect or disk keeps its luminance.
// - A sphere of radius r seen from afar is a disk of area pi r², so its intensity is L pi r² candela.
// - A tube emits the flux pi L A from its surface A, the mean intensity L A / 4 over all directions.
// - A distant light fills a disk of the sky of angular radius a: its illuminance is L pi sin² a lux.
//
// A punctual light has no surface: it takes the limit of a normalized light that shrinks. The scale
// of a scene node does not change the size of its light, where that of a USD prim does.
func readLight(builder: *const SceneBuilder, prim: u32, world: Affine)->Light
{
    const Pi = Math.ConstF64.Pi
    let element      = ref builder.stage.prims[prim]
    let code         = builder.timeStart
    let exposure     = inputAt(element, "exposure", code, 0)
    let isNormalized = inputAt(element, "normalize", code, 0) != 0
    var result: #returntype
    result.name = builder.nameOf(prim)

    result.color = emittedColor(element, code)

    // Sizes on each axis, in meters.
    let scaleX = world.axisScale(0)
    let scaleY = world.axisScale(1)
    let scaleZ = world.axisScale(2)
    let units  = builder.metersPerUnit
    var level  = Math.max(inputAt(element, "intensity", code, element.typeName == "DistantLight" ? 50000 : 1), 0_f64) * Math.pow(2_f64, exposure)

    switch element.typeName.toString()
    {
    case "DistantLight":
        result.kind = .Directional
        let angle = Math.clamp(inputAt(element, "angle", code, 0.53), 0_f64, 180_f64)
        let sine  = Math.sin(Math.toRadians(angle) * 0.5)
        if sine > 0
        {
            result.angularDiameter = Angle.fromDegrees(cast(f32, angle))
            level *= isNormalized ? 1 : Pi * sine * sine
        }

    case "RectLight":
        let width  = Math.abs(inputAt(element, "width", code, 1)) * scaleX
        let height = Math.abs(inputAt(element, "height", code, 1)) * scaleY
        let area   = width * height
        if isNormalized and area > 0
        {
            level /= area / (units * units)
        }

        result.kind   = .Rect
        result.width  = cast(f32, width)
        result.height = cast(f32, height)
        narrow(element, code, ref result, ref level, area)

    case "DiskLight":
        let radius = Math.abs(inputAt(element, "radius", code, 0.5)) * Math.sqrt(scaleX * scaleY)
        let area   = Pi * radius * radius
        if isNormalized and area > 0
        {
            level /= area / (units * units)
        }

        result.kind   = .Disk
        result.radius = cast(f32, radius)
        narrow(element, code, ref result, ref level, area)

    case "CylinderLight":
        var radius = Math.abs(inputAt(element, "radius", code, 0.5)) * Math.sqrt(scaleY * scaleZ)
        let length = Math.abs(inputAt(element, "length", code, 1)) * scaleX
        let side   = 2 * Pi * radius * length
        if inputAt(element, "treatAsLine", code, 0) != 0 or side == 0
        {
            // The side shrinks with the radius: its flux tends to pi times the normalized level.
            level  *= (isNormalized or side == 0 ? units * units : side) / 4
            radius = 0
        }
        else
        {
            // The caps of a tube are round and emit as its side does.
            let surface = side + 4 * Pi * radius * radius
            level *= (isNormalized ? surface * units * units / side : surface) / 4
        }

        result.kind   = .Tube
        result.radius = cast(f32, radius)
        result.length = cast(f32, length)

    default:
        let radius  = Math.abs(inputAt(element, "radius", code, 0.5)) * Math.pow(scaleX * scaleY * scaleZ, 1.0 / 3.0)
        let isPoint = inputAt(element, "treatAsPoint", code, 0) != 0 or radius == 0

        // The area of the sphere is four times the one of the disk it looks like.
        level         *= isNormalized or radius == 0 ? units * units / 4 : Pi * radius * radius
        result.kind   = .Point
        result.radius = isPoint ? 0 : cast(f32, radius)
        narrow(element, code, ref result, ref level, 1)
    }

    result.intensity = cast(f32, level)
    if not Math.isFinite(result.intensity)
    {
        result.intensity = 0
    }

    return result
}

// Turns a light that `UsdLuxShapingAPI` narrows to a cone into a spot, the only shape with one in
// the scene. A surface of `area` and luminance `level` shines with their product along its axis,
// like a sphere of the same section.
private func narrow(element: *const Prim, code: f64, light: *Light, level: *f64, area: f64)
{
    let angle = inputAt(element, "shaping:cone:angle", code, 90)
    if angle <= 0 or angle >= 90
    {
        return
    }

    let softness = Math.saturate(inputAt(element, "shaping:cone:softness", code, 0))
    light.outerConeAngle = Angle.fromDegrees(cast(f32, angle))
    light.innerConeAngle = Angle.fromDegrees(cast(f32, angle * (1 - softness)))
    if light.kind != .Point
    {
        light.radius = cast(f32, Math.sqrt(area / Math.ConstF64.Pi))
        deref level  = deref level * area
    }

    light.kind = .Spot
}

// Returns the light parameter `name`, which older files author without its namespace.
func inputAt(element: *const Prim, name: string, code, fallback: f64)->f64
{
    return element.numberAt(Format.toString("inputs:%", name), code, element.numberAt(name, code, fallback))
}

// Returns the linear color of the light prim `element`, its temperature included.
func emittedColor(element: *const Prim, code: f64)->Vector3
{
    let color = inputColor(element, code)
    if inputAt(element, "enableColorTemperature", code, 0) == 0
    {
        return color
    }

    return color * temperatureColor(inputAt(element, "colorTemperature", code, 6500))
}

private func inputColor(element: *const Prim, code: f64)->Vector3
{
    for name in ["inputs:color", "color"]
    {
        let property = element.property(name)
        if property == null
        {
            continue
        }

        let numbers = property.numbersAt(code)
        if numbers.count == 3
        {
            let color = Vector3{cast(f32, numbers[0]), cast(f32, numbers[1]), cast(f32, numbers[2])}
            return color.isFinite() ? Vector3.max(color, Vector3.Zero) : Vector3.One
        }
    }

    return Vector3.One
}

// Returns the linear Rec. 709 color of a black body at `kelvin`, of luminance one. UsdLux keeps
// temperatures between 1000 and 10000 K and takes 6500 K for white.
private func temperatureColor(kelvin: f64)->Vector3
{
    let white  = planckianColor(6500)
    let color  = planckianColor(Math.clamp(kelvin, 1000_f64, 10000_f64))
    let scaled = Vector3.max(color / white, Vector3.Zero)
    return scaled / (0.2126 * scaled.x + 0.7152 * scaled.y + 0.0722 * scaled.z)
}

// Follows the locus of Planck with the cubic fits of Kim et al. (2002), and
// returns its color of luminance one.
private func planckianColor(kelvin: f64)->Vector3
{
    let k = 1000 / Math.max(kelvin, 1667_f64)
    let x = kelvin <= 4000 ? ((-0.2661239 * k - 0.2343589) * k + 0.8776956) * k + 0.179910 :
            ((-3.0258469 * k + 2.1070379) * k + 0.2226347) * k + 0.240390
    var y: f64
    if kelvin <= 2222
    {
        y = ((-1.1063814 * x - 1.34811020) * x + 2.18555832) * x - 0.20219683
    }
    else if kelvin <= 4000
    {
        y = ((-0.9549476 * x - 1.37418593) * x + 2.09137015) * x - 0.16748867
    }
    else
    {
        y = ((3.0817580 * x - 5.87338670) * x + 3.75112997) * x - 0.37001483
    }

    let bigX = x / y
    let bigZ = (1 - x - y) / y
    return {cast(f32, 3.2404542 * bigX - 1.5371385 - 0.4985314 * bigZ),
            cast(f32, -0.9692660 * bigX + 1.8760108 + 0.0415560 * bigZ),
            cast(f32, 0.0556434 * bigX - 0.2040259 + 1.0572252 * bigZ)}
}
