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

        matrix = matrix.multiplied(Matrix4x4.createTranslation(afterRotation * meters))
        for row in 4
        {
            for column in 4 where not Math.isFinite(matrix.m[row, column])
            {
                fail InvalidFormatError{"Maya transform exceeds the finite matrix range"}
            }
        }

        return matrix
    }
}
