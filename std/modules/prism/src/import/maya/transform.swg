#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

// Maya stores the six orders differently from FBX.
private const RotationOrders = [0_s64, 2, 4, 1, 3, 5]

struct Placement
{
    translation:     Vector3
    rotation:        Vector3
    scale:           Vector3 = {1, 1, 1}
    shear:           Vector3
    rotateAxis:      Vector3
    jointOrient:     Vector3
    rotatePivot:     Vector3
    rotatePivotMove: Vector3
    scalePivot:      Vector3
    scalePivotMove:  Vector3
    order:           u32
    inherits:        bool    = true

    // Matrix applied between the local matrix and the parent's, when the node has one.
    offset:    Matrix4x4
    hasOffset: bool

    // Segment scale compensation of a joint: `inverseScale` holds the scale it removes, fed by
    // the node `scaleSource` when the file connects one.
    inverseScale: Vector3 = {1, 1, 1}
    scaleSource:  u32     = Missing
    compensates:  bool    = true
}

impl Placement
{
    mtd read!{T}(name: string, reader: *T) fail
    {
        let attribute = name.count != 0 and name[0] == '.' ? name[1 until] : name
        switch attribute
        {
        case "t", "translate":
            .translation = try reader.vector3()

        case "tx", "translateX":
            .translation.x = try reader.number()

        case "ty", "translateY":
            .translation.y = try reader.number()

        case "tz", "translateZ":
            .translation.z = try reader.number()

        case "r", "rotate":
            .rotation = try reader.vector3()

        case "rx", "rotateX":
            .rotation.x = try reader.number()

        case "ry", "rotateY":
            .rotation.y = try reader.number()

        case "rz", "rotateZ":
            .rotation.z = try reader.number()

        case "s", "scale":
            .scale = try reader.vector3()

        case "sx", "scaleX":
            .scale.x = try reader.number()

        case "sy", "scaleY":
            .scale.y = try reader.number()

        case "sz", "scaleZ":
            .scale.z = try reader.number()

        case "sh", "shear":
            .shear = try reader.vector3()

        case "ra", "rotateAxis":
            .rotateAxis = try reader.vector3()

        case "jo", "jointOrient":
            .jointOrient = try reader.vector3()

        case "rp", "rotatePivot":
            .rotatePivot = try reader.vector3()

        case "rpt", "rotatePivotTranslate":
            .rotatePivotMove = try reader.vector3()

        case "sp", "scalePivot":
            .scalePivot = try reader.vector3()

        case "spt", "scalePivotTranslate":
            .scalePivotMove = try reader.vector3()

        case "opm", "offsetParentMatrix":
            for row in 4
            {
                for column in 4
                {
                    .offset.m[row, column] = try reader.number()
                }
            }

            .hasOffset = true

        case "is", "inverseScale":
            .inverseScale = try reader.vector3()

        case "ssc", "segmentScaleCompensate":
            .compensates = try reader.boolean()

        case "it", "inheritsTransform":
            .inherits = try reader.boolean()

        case "ro", "rotateOrder":
            let order = try reader.integer()
            if order < 0 or order >= 6
            {
                fail invalidError("Maya rotation order needs a value from 0 to 5, found %", order)
            }

            .order = cast(u32, order)

        default:
            try reader.skipArguments()
        }
    }

    mtd const rotationOf(degrees: f32)->Quaternion
    {
        let turn  = Fbx.eulerRotation(.rotation * degrees, RotationOrders[.order])
        let axis  = Fbx.eulerRotation(.rotateAxis * degrees, 0)
        let joint = Fbx.eulerRotation(.jointOrient * degrees, 0)
        return joint.multiply(turn).multiply(axis).normalized()
    }

    // Maya documents the compensation of a joint as S * RA * R * JO * IS * T, which has no place
    // for the pivots and the shear of other transforms.
    mtd const canCompensate()->bool
        => .shear.isZero() and
           .rotatePivot.isZero() and
           .rotatePivotMove.isZero() and
           .scalePivot.isZero() and
           .scalePivotMove.isZero()

    // The factors that undo `inverseScale`, or one for an axis that compensates nothing.
    mtd const compensation(inverseScale: Vector3)->Vector3
    {
        var result = Vector3{1, 1, 1}
        if .compensates and .canCompensate() and inverseScale.x != 0 and inverseScale.y != 0 and inverseScale.z != 0
        {
            result = {1 / inverseScale.x, 1 / inverseScale.y, 1 / inverseScale.z}
        }

        return result
    }

    // Offset parent matrix with its translation in meters.
    mtd const offsetMatrix(meters: f32)->Matrix4x4 fail
    {
        var result = .offset
        for axis in 3
        {
            result.m[3, axis] *= meters
        }

        try requireFinite(result)
        return result
    }

    // The local matrix, without the offset parent matrix.
    mtd const matrix(meters, degrees: f32)->Matrix4x4 fail
    {
        let rotation = Fbx.eulerRotation(.rotation * degrees, RotationOrders[.order])
        let axis     = Fbx.eulerRotation(.rotateAxis * degrees, 0)
        var shear    = Matrix4x4.createIdentity()
        shear.m[1, 0] = .shear.x
        shear.m[2, 0] = .shear.y
        shear.m[2, 1] = .shear.z

        let afterScale    = .scalePivot + .scalePivotMove - .rotatePivot
        let afterRotation = .rotatePivot + .rotatePivotMove + .translation
        var matrix        = Matrix4x4.createTranslation(-.scalePivot * meters)
        matrix = matrix.multiplied(Matrix4x4.createScale(.scale))
        matrix = matrix.multiplied(shear)
        matrix = matrix.multiplied(Matrix4x4.createTranslation(afterScale * meters))
        matrix = matrix.multiplied(axis.toMatrix4x4())
        matrix = matrix.multiplied(rotation.toMatrix4x4())
        if not .jointOrient.isZero()
        {
            matrix = matrix.multiplied(Fbx.eulerRotation(.jointOrient * degrees, 0).toMatrix4x4())
        }

        let compensation = .compensation(.inverseScale)
        if compensation != Vector3.One
        {
            matrix = matrix.multiplied(Matrix4x4.createScale(compensation))
        }

        matrix = matrix.multiplied(Matrix4x4.createTranslation(afterRotation * meters))
        try requireFinite(matrix)
        return matrix
    }
}

private func requireFinite(matrix: Matrix4x4) fail
{
    for row in 4
    {
        for column in 4 where not Math.isFinite(matrix.m[row, column])
        {
            fail InvalidFormatError{"Maya transform exceeds the finite matrix range"}
        }
    }
}

// Splits the shear matrix into a rotation, a scale and a second rotation, applied in that order.
// A shear keeps volumes, so none of the three scales vanishes and both rotations are proper.
func splitShear(shear: Vector3)->struct {first: Quaternion, scale: Vector3, second: Quaternion}
{
    let matrix: [3, 3] f64 = [[1, 0, 0], [shear.x, 1, 0], [shear.y, shear.z, 1]]

    // Jacobi rotations turn the symmetric product of the matrix with itself into a diagonal one,
    // and accumulate its eigenvectors as the columns of `axes`.
    var square: [3, 3] f64
    for row in 3
    {
        for column in 3
        {
            square[row, column] = matrix[0, row] * matrix[0, column] +
                                  matrix[1, row] * matrix[1, column] +
                                  matrix[2, row] * matrix[2, column]
        }
    }

    var axes: [3, 3] f64 = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
    for _ in 16
    {
        for pair in [[0_u64, 1], [0, 2], [1, 2]]
        {
            let p = pair[0]
            let q = pair[1]
            if Math.abs(square[p, q]) <= 1e-14
            {
                continue
            }

            let theta   = (square[q, q] - square[p, p]) / (2 * square[p, q])
            let tangent = (theta < 0 ? -1_f64 : 1) / (Math.abs(theta) + Math.sqrt(theta * theta + 1))
            let cosine  = 1 / Math.sqrt(tangent * tangent + 1)
            let sine    = tangent * cosine
            for index in 3
            {
                let a = square[index, p]
                let b = square[index, q]
                square[index, p] = cosine * a - sine * b
                square[index, q] = sine * a + cosine * b
                let c = axes[index, p]
                let d = axes[index, q]
                axes[index, p] = cosine * c - sine * d
                axes[index, q] = sine * c + cosine * d
            }

            for index in 3
            {
                let a = square[p, index]
                let b = square[q, index]
                square[p, index] = cosine * a - sine * b
                square[q, index] = sine * a + cosine * b
            }
        }
    }

    let determinant = axes[0, 0] * (axes[1, 1] * axes[2, 2] - axes[1, 2] * axes[2, 1]) -
                      axes[0, 1] * (axes[1, 0] * axes[2, 2] - axes[1, 2] * axes[2, 0]) +
                      axes[0, 2] * (axes[1, 0] * axes[2, 1] - axes[1, 1] * axes[2, 0])
    if determinant < 0
    {
        for index in 3
        {
            axes[index, 2] = -axes[index, 2]
        }
    }

    var scale: [3] f64
    var first  = Usd.Affine.Identity
    var second = Usd.Affine.Identity
    for axis in 3
    {
        scale[axis] = Math.sqrt(square[axis, axis])
        for row in 3
        {
            first.m[row, axis]  = (matrix[row, 0] * axes[0, axis] + matrix[row, 1] * axes[1, axis] + matrix[row, 2] * axes[2, axis]) / scale[axis]
            second.m[axis, row] = axes[row, axis]
        }
    }

    return {first.decomposed().placement.rotation.toQuaternion(),
            {cast(f32, scale[0]), cast(f32, scale[1]), cast(f32, scale[2])},
            second.decomposed().placement.rotation.toQuaternion()}
}
