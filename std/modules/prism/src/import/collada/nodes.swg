#global #[Swag.StrictSafety]
#global namespace Collada

using Core, Core.Math, Usd

// The space of a document, and how to bring it to meters with Y up.
struct DocumentSpace
{
    meters:   f32        = 1
    rotation: Quaternion = Quaternion.Identity
}

impl DocumentSpace
{
    func read(document: *const Document)->DocumentSpace fail
    {
        var result: #returntype
        let asset = document.child(document.root(), "asset")
        let unit  = document.child(asset, "unit")
        if unit != NoElement
        {
            let text   = document.attribute(unit, "meter")
            let meters = catch StrConv.toF32(text) orelse 1
            if meters > 0 and Math.isFinite(meters)
            {
                result.meters = meters
            }
        }

        const QuarterTurn = Math.ConstF32.Pi / 2
        switch document.content(document.child(asset, "up_axis"))
        {
        case "X_UP": result.rotation = Quaternion.fromAxisAngle(Vector3.UnitZ, QuarterTurn)
        case "Z_UP": result.rotation = Quaternion.fromAxisAngle(Vector3.UnitX, -QuarterTurn)
        default:     break
        }

        return result
    }

    mtd const isIdentity()->bool => .meters == 1 and .rotation == Quaternion.Identity
}

private const TransformNames: [..] const string = ["matrix", "translate", "rotate", "scale", "skew", "lookat"]

func isTransform(name: string)->bool => Slice.contains(TransformNames, name)

// Returns the transform of a `node` element: its transform elements, the last of which applies first.
func transformOf(document: *const Document, node: u32)->Affine fail
{
    var result = Affine.Identity
    for child in document.children(node) where isTransform(document.name(child))
    {
        result = (try stepOf(document, child)).multiplied(result)
    }

    if not result.isFinite()
    {
        fail invalidError("COLLADA node \"%\" has a transform that is not finite", shown(document.label(node)))
    }

    return result
}

private func stepOf(document: *const Document, element: u32)->Affine fail
{
    let name   = document.name(element)
    let values = try document.floats(element)
    var result = Affine.Identity

    func need(document: *const Document, element: u32, values: Array!{f32}, count: u64) fail
    {
        if values.count < count
        {
            fail invalidError("COLLADA element <%> has % numbers instead of %", document.name(element), values.count, count)
        }
    }

    switch name
    {
    case "translate":
        try need(document, element, values, 3)
        for axis in 3
        {
            result.m[3, axis] = values[axis]
        }

    case "scale":
        try need(document, element, values, 3)
        for axis in 3
        {
            result.m[axis, axis] = values[axis]
        }

    case "rotate":
        try need(document, element, values, 4)
        let axis   = Vector3{values[0], values[1], values[2]}
        let length = Math.sqrt(axisLengthSquared(axis))
        if length == 0
        {
            return result
        }

        let half = Math.toRadians(cast(f64, values[3])) * 0.5
        let sine = Math.sin(half) / length
        return Affine.ofPlacement({rotation: {axis.x * sine, axis.y * sine, axis.z * sine, Math.cos(half)}})

    case "matrix":

        // Rows first, for column vectors.
        try need(document, element, values, 16)
        for row in 4
        {
            for column in 3
            {
                result.m[row, column] = values[column * 4 + row]
            }
        }

    case "skew":
        try need(document, element, values, 7)
        return skewOf(values[0], {values[1], values[2], values[3]}, {values[4], values[5], values[6]})

    case "lookat":
        try need(document, element, values, 9)
        let eye  = Vector3{values[0], values[1], values[2]}
        let back = (eye - Vector3{values[3], values[4], values[5]}).normalizedOrZero()
        let side = Vector3{values[6], values[7], values[8]}.cross(back).normalizedOrZero()
        if side.isZero()
        {
            for axis in 3
            {
                result.m[3, axis] = values[axis]
            }

            return result
        }

        for vector, row in [side, back.cross(side), back, eye]
        {
            result.m[row, 0] = vector.x
            result.m[row, 1] = vector.y
            result.m[row, 2] = vector.z
        }

    default:
        break
    }

    return result
}

private func axisLengthSquared(axis: Vector3)->f64
    => cast(f64, axis.x) * axis.x + cast(f64, axis.y) * axis.y + cast(f64, axis.z) * axis.z

// Returns the shear that turns `turned` by `degrees` toward `along`, and moves points along the
// latter only.
private func skewOf(degrees: f32, turned, along: Vector3)->Affine
{
    var result    = Affine.Identity
    let direction = along.normalizedOrZero()
    let height    = turned - direction * turned.dot(direction)
    let normal    = height.normalizedOrZero()
    if direction.isZero() or normal.isZero()
    {
        return result
    }

    let start = Math.atan2(turned.dot(direction), turned.dot(normal))
    let shift = Math.tan(start + Math.toRadians(degrees)) - Math.tan(start)
    let from  = [normal.x, normal.y, normal.z]
    let moved = [direction.x, direction.y, direction.z]
    for row in 3
    {
        for column in 3
        {
            result.m[row, column] += cast(f64, from[row]) * moved[column] * shift
        }
    }

    return result
}

// Reads what a `light` element describes, without its name. Returns false for one that lights everything
// alike.
func readLight(document: *const Document, element: u32, meters: f32, result: *Light)->bool fail
{
    let technique = document.child(element, "technique_common")
    var kind      = NoElement
    for child in document.children(technique)
    {
        let name = document.name(child)
        if name == "ambient" or name == "directional" or name == "point" or name == "spot"
        {
            kind = child
            break
        }
    }

    if kind == NoElement or document.name(kind) == "ambient"
    {
        return false
    }

    let color = document.child(kind, "color")
    if color != NoElement
    {
        let values = try document.floats(color)
        if values.count >= 3
        {
            result.color = {Math.max(values[0], 0), Math.max(values[1], 0), Math.max(values[2], 0)}
        }
    }

    if document.name(kind) == "directional"
    {
        result.kind = .Directional
        return true
    }

    // A light that only fades with the square of the distance states what it gives at one unit.
    // Lights that fade otherwise, or not at all, keep the brightness of their color.
    let constant  = try document.number(document.child(kind, "constant_attenuation"), 1)
    let linear    = try document.number(document.child(kind, "linear_attenuation"), 0)
    let quadratic = try document.number(document.child(kind, "quadratic_attenuation"), 0)
    if constant == 0 and linear == 0 and quadratic > 0
    {
        let intensity = meters * meters / quadratic
        result.intensity = Math.isFinite(intensity) ? intensity : 1
    }

    if document.name(kind) == "spot"
    {
        // The file states a full angle, and Prism the one from the axis. A null exponent lights the
        // whole cone alike, and the others fade from the axis on.
        let angle    = Math.clamp(try document.number(document.child(kind, "falloff_angle"), 180), 0.01, 179)
        let exponent = try document.number(document.child(kind, "falloff_exponent"), 0)
        result.kind = .Spot
        result.outerConeAngle = Angle.fromDegrees(angle / 2)
        result.innerConeAngle = Angle.fromDegrees(angle / 2 * (1 - Math.saturate(exponent)))
    }

    return true
}

// Returns the camera that a `camera` element describes, without its name.
func cameraOf(document: *const Document, element: u32, meters: f32)->Camera fail
{
    var result: #returntype
    let technique = document.child(document.child(element, "optics"), "technique_common")
    var lens      = document.child(technique, "orthographic")
    let isFlat    = lens != NoElement
    if not isFlat
    {
        lens = document.child(technique, "perspective")
    }

    func value(document: *const Document, lens: u32, name: string)->f32 fail
        => Math.max(try document.number(document.child(lens, name), 0), 0)

    let near = try value(document, lens, "znear") * meters
    let far  = try value(document, lens, "zfar") * meters
    result.nearPlane = near > 0 ? near : result.nearPlane
    result.farPlane  = far > result.nearPlane ? far : 0
    var ratio = try value(document, lens, "aspect_ratio")
    if isFlat
    {
        // Half of the width and of the height, of which the ratio gives a missing one.
        var width  = try value(document, lens, "xmag") * meters
        var height = try value(document, lens, "ymag") * meters
        ratio           = ratio > 0 ? ratio : 1
        width           = width > 0 ? width : height > 0 ? height * ratio : 1
        height          = height > 0 ? height : width / ratio
        result.kind     = .Orthographic
        result.xMagnify = Math.max(width, 1e-6)
        result.yMagnify = Math.max(height, 1e-6)
        result.farPlane = result.farPlane > 0 ? result.farPlane : result.nearPlane * 1e5
        return result
    }

    func slope(degrees: f32)->f32 => Math.tan(Math.toRadians(Math.clamp(degrees, 0.01, 179)) / 2)
    let across = try value(document, lens, "xfov")
    let up     = try value(document, lens, "yfov")
    if across > 0 and up > 0
    {
        result.aspect = slope(across) / slope(up)
    }
    else
    {
        result.aspect = ratio
    }

    if up > 0
    {
        result.verticalFov = Angle.fromDegrees(Math.clamp(up, 0.01, 179))
    }
    else if across > 0
    {
        // Without a ratio, the view is as wide as those of the time of the format.
        const UsualRatio = 4.0_f32 / 3
        result.verticalFov = Angle.fromRadians(2 * Math.atan(slope(across) / (ratio > 0 ? ratio : UsualRatio)))
    }

    return result
}
