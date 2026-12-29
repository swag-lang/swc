#global #[Swag.StrictSafety]
#global namespace Fbx

using Core, Core.Math

// How the scale of the parent reaches a model.
enum InheritType: s64
{
    AlongLocalAxes = 0     // It applies along the axes of the model, not of the parent.
    Standard       = 1     // The parent transform applies as a whole.
    WithoutScale   = 2     // It is not inherited.
}

// The transform of a model: the animated translation, rotation and scale, and the constant
// offsets, pivots and rotations around them. A point is mapped, for column vectors, by
//
// `T * Roff * Rp * Rpre * R * Rpost^-1 * Rp^-1 * Soff * Sp * S * Sp^-1`
//
// The scale applies first and along the axes, so the product is always a translation, a rotation
// and a scale.
struct ModelTransform
{
    translation:    Vector3
    rotation:       Vector3     // Euler angles in degrees.
    scale:          Vector3
    rotationOffset: Vector3
    rotationPivot:  Vector3
    scaleOffset:    Vector3
    scalePivot:     Vector3
    preRotation:    Quaternion
    postRotation:   Quaternion     // Inverse of the rotation the file states.
    order:          s64
    inherit:        InheritType
}

impl ModelTransform
{
    func read(graph: *const ObjectGraph, model: u32)->ModelTransform
    {
        var result: #returntype
        result.translation    = graph.vectorProperty(model, "Lcl Translation")
        result.rotation       = graph.vectorProperty(model, "Lcl Rotation")
        result.scale          = graph.vectorProperty(model, "Lcl Scaling", {1, 1, 1})
        result.rotationOffset = graph.vectorProperty(model, "RotationOffset")
        result.rotationPivot  = graph.vectorProperty(model, "RotationPivot")
        result.scaleOffset    = graph.vectorProperty(model, "ScalingOffset")
        result.scalePivot     = graph.vectorProperty(model, "ScalingPivot")
        result.preRotation    = Quaternion.Identity
        result.postRotation   = Quaternion.Identity

        // The switch covers the extra rotations and the order, not the pivots.
        if graph.integerProperty(model, "RotationActive", 1)
        {
            result.order = graph.integerProperty(model, "RotationOrder", 0)
            if not graph.integerProperty(model, "RotationSpaceForLimitOnly", 0)
            {
                result.preRotation  = eulerRotation(graph.vectorProperty(model, "PreRotation"), 0)
                result.postRotation = eulerRotation(graph.vectorProperty(model, "PostRotation"), 0).conjugate()
            }
        }

        switch graph.integerProperty(model, "InheritType", 1)
        {
        case 0:  result.inherit = .AlongLocalAxes
        case 2:  result.inherit = .WithoutScale
        default: result.inherit = .Standard
        }

        return result
    }

    // Returns the transform of the geometry a model places, which its children do not inherit.
    func readGeometric(graph: *const ObjectGraph, model: u32)->Transform3
    {
        return {graph.vectorProperty(model, "GeometricTranslation"),
                eulerRotation(graph.vectorProperty(model, "GeometricRotation"), 0),
                graph.vectorProperty(model, "GeometricScaling", {1, 1, 1})}
    }
}

impl ModelTransform
{
    // Returns the transform to the parent for one animated state. `parentScale` is the scale of
    // the parent, which matters only to a model that does not inherit it the standard way.
    mtd const local(translation: Vector3, rotation: Quaternion, scale, parentScale: Vector3)->Transform3
    {
        let turn   = .localRotation(rotation)
        let inner  = .scaleOffset + .scalePivot - .rotationPivot - .scalePivot * scale
        var result = Transform3{translation + .rotationOffset + .rotationPivot + turn.rotate(inner), turn, scale}
        if .inherit != .Standard
        {
            result.scale = {scale.x * .inheritedScale(turn.rotate(Vector3.UnitX), parentScale, parentScale.x),
                            scale.y * .inheritedScale(turn.rotate(Vector3.UnitY), parentScale, parentScale.y),
                            scale.z * .inheritedScale(turn.rotate(Vector3.UnitZ), parentScale, parentScale.z)}
        }

        return result
    }

    // Returns the rotation of `local`, which depends on `rotation` alone.
    mtd const localRotation(rotation: Quaternion)->Quaternion => .preRotation.multiply(rotation).multiply(.postRotation)

    // Returns the factor that turns the effect of the parent scale on `axis`, a local axis seen
    // from the parent, into the wanted one. It is exact when the parent scale is uniform or the
    // axis follows one of the parent; otherwise it keeps the length and accepts the shear.
    private mtd const inheritedScale(axis, parentScale: Vector3, alongAxis: f32)->f32
    {
        let wanted    = .inherit == .AlongLocalAxes ? alongAxis : 1
        let isUniform = parentScale.x == parentScale.y and parentScale.y == parentScale.z
        let applied   = isUniform ? parentScale.x : (axis * parentScale).length()
        return applied != 0 ? wanted / applied : 1
    }

    // Returns the transform to the parent at rest.
    mtd const rest(parentScale: Vector3)->Transform3
        => .local(.translation, eulerRotation(.rotation, .order), .scale, parentScale)

    // Reports whether turning or scaling the model also moves its origin.
    mtd const hasPivots()->bool
        => not .rotationPivot.isZero() or not .scalePivot.isZero() or not .scaleOffset.isZero()
}

// Returns the rotation of Euler angles in degrees. Order `XYZ` turns around X first.
func eulerRotation(degrees: Vector3, order: s64)->Quaternion
{
    let x = Quaternion.fromAxisAngle(Vector3.UnitX, Math.toRadians(degrees.x))
    let y = Quaternion.fromAxisAngle(Vector3.UnitY, Math.toRadians(degrees.y))
    let z = Quaternion.fromAxisAngle(Vector3.UnitZ, Math.toRadians(degrees.z))
    var result: #returntype
    switch order
    {
    case 1:
        result = y.multiply(z).multiply(x)     // XZY

    case 2:
        result = x.multiply(z).multiply(y)     // YZX

    case 3:
        result = z.multiply(x).multiply(y)     // YXZ

    case 4:
        result = y.multiply(x).multiply(z)     // ZXY

    case 5:
        result = x.multiply(y).multiply(z)     // ZYX

    default:
        result = z.multiply(y).multiply(x)     // XYZ, and the spheric order that uses it.
    }

    return result.normalized()
}
