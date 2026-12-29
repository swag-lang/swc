#global #[Swag.StrictSafety]
#global namespace Usd

using Core

// The value a USDA type name stands for.
struct ValueTypeName
{
    type:    ValueType     // `Invalid` for a type this module does not know, `opaque` and `group` included.
    isArray: bool
}

// Resolves the type name of an attribute or of a dictionary entry, such as `point3f[]`.
//
// Roles (point, normal, color...) share the value type of their storage. A `duration` is stored as
// a double, unlike `timecode`, because the offset of a layer does not move it.
func valueTypeOf(typeName: string)->ValueTypeName
{
    var name    = typeName
    var isArray = false
    if name.count > 2 and name[name.count - 2] == '[' and name[name.count - 1] == ']'
    {
        name    = name[until name.count - 2]
        isArray = true
    }

    switch name
    {
    case "bool":                                                                return {.Bool, isArray}
    case "uchar":                                                               return {.UChar, isArray}
    case "int":                                                                 return {.Int, isArray}
    case "uint":                                                                return {.UInt, isArray}
    case "int64":                                                               return {.Int64, isArray}
    case "uint64":                                                              return {.UInt64, isArray}
    case "half":                                                                return {.Half, isArray}
    case "float":                                                               return {.Float, isArray}
    case "double", "duration":                                                  return {.Double, isArray}
    case "timecode":                                                            return {.TimeCode, isArray}
    case "string":                                                              return {.String, isArray}
    case "token":                                                               return {.Token, isArray}
    case "asset":                                                               return {.AssetPath, isArray}
    case "pathExpression":                                                      return {.PathExpression, isArray}
    case "dictionary":                                                          return {isArray ? ValueType.Invalid : ValueType.Dictionary, false}
    case "int2":                                                                return {.Vec2i, isArray}
    case "half2", "texCoord2h":                                                 return {.Vec2h, isArray}
    case "float2", "texCoord2f":                                                return {.Vec2f, isArray}
    case "double2", "texCoord2d":                                               return {.Vec2d, isArray}
    case "int3":                                                                return {.Vec3i, isArray}
    case "half3", "point3h", "vector3h", "normal3h", "color3h", "texCoord3h":   return {.Vec3h, isArray}
    case "float3", "point3f", "vector3f", "normal3f", "color3f", "texCoord3f":  return {.Vec3f, isArray}
    case "double3", "point3d", "vector3d", "normal3d", "color3d", "texCoord3d": return {.Vec3d, isArray}
    case "int4":                                                                return {.Vec4i, isArray}
    case "half4", "color4h":                                                    return {.Vec4h, isArray}
    case "float4", "color4f":                                                   return {.Vec4f, isArray}
    case "double4", "color4d":                                                  return {.Vec4d, isArray}
    case "quath":                                                               return {.Quath, isArray}
    case "quatf":                                                               return {.Quatf, isArray}
    case "quatd":                                                               return {.Quatd, isArray}
    case "matrix2d":                                                            return {.Matrix2d, isArray}
    case "matrix3d":                                                            return {.Matrix3d, isArray}
    case "matrix4d", "frame4d":                                                 return {.Matrix4d, isArray}

    // Names of the first versions of the format, still in old files.
    case "Vec2i":                                       return {.Vec2i, isArray}
    case "Vec2h":                                       return {.Vec2h, isArray}
    case "Vec2f":                                       return {.Vec2f, isArray}
    case "Vec2d":                                       return {.Vec2d, isArray}
    case "Vec3i":                                       return {.Vec3i, isArray}
    case "Vec3h":                                       return {.Vec3h, isArray}
    case "Vec3f", "PointFloat", "NormalFloat", "VectorFloat", "ColorFloat": return {.Vec3f, isArray}
    case "Vec3d", "Point", "Normal", "Vector", "Color": return {.Vec3d, isArray}
    case "Vec4i":                                       return {.Vec4i, isArray}
    case "Vec4h":                                       return {.Vec4h, isArray}
    case "Vec4f":                                       return {.Vec4f, isArray}
    case "Vec4d":                                       return {.Vec4d, isArray}
    case "Quath":                                       return {.Quath, isArray}
    case "Quatf":                                       return {.Quatf, isArray}
    case "Quatd":                                       return {.Quatd, isArray}
    case "Matrix2d":                                    return {.Matrix2d, isArray}
    case "Matrix3d":                                    return {.Matrix3d, isArray}
    case "Matrix4d", "Frame", "Transform":              return {.Matrix4d, isArray}
    case "PointIndex", "EdgeIndex", "FaceIndex":        return {.Int, isArray}
    }

    return {.Invalid, isArray}
}

// Names the USDA type of `value` when its source gives none, empty for a type text cannot declare.
func typeNameOf(value: Value)->String
{
    func scalarName(type: ValueType)->string
    {
        switch type
        {
        case .Bool:                  return "bool"
        case .UChar:                 return "uchar"
        case .Int:                   return "int"
        case .UInt:                  return "uint"
        case .Int64:                 return "int64"
        case .UInt64:                return "uint64"
        case .Half:                  return "half"
        case .Float:                 return "float"
        case .Double, .DoubleVector: return "double"
        case .TimeCode:              return "timecode"
        case .String, .StringVector: return "string"
        case .Token, .TokenVector:   return "token"
        case .AssetPath:             return "asset"
        case .PathExpression:        return "pathExpression"
        case .Dictionary:            return "dictionary"
        case .Vec2i:                 return "int2"
        case .Vec2h:                 return "half2"
        case .Vec2f:                 return "float2"
        case .Vec2d:                 return "double2"
        case .Vec3i:                 return "int3"
        case .Vec3h:                 return "half3"
        case .Vec3f:                 return "float3"
        case .Vec3d:                 return "double3"
        case .Vec4i:                 return "int4"
        case .Vec4h:                 return "half4"
        case .Vec4f:                 return "float4"
        case .Vec4d:                 return "double4"
        case .Quath:                 return "quath"
        case .Quatf:                 return "quatf"
        case .Quatd:                 return "quatd"
        case .Matrix2d:              return "matrix2d"
        case .Matrix3d:              return "matrix3d"
        case .Matrix4d:              return "matrix4d"
        default:                     return ""
        }
    }

    var result = String.from(scalarName(value.type))
    let isList = value.isArray or
                 value.type == .DoubleVector or
                 value.type == .StringVector or
                 value.type == .TokenVector
    if isList and not result.isEmpty()
    {
        result += "[]"
    }

    return result
}

// Rounds to the nearest half-precision number, ties to even. A magnitude out of range is infinite.
func floatToHalf(value: f32)->u16
{
    let bits      = cast #bit(u32, value)
    let sign      = cast(u16, (bits >> 16) & 0x8000)
    let magnitude = bits & 0x7FFF_FFFF
    if magnitude > 0x7F80_0000
    {
        return sign | 0x7E00
    }

    // 65520 is halfway between the largest half and the next power of two.
    if magnitude >= 0x477F_F000
    {
        return sign | 0x7C00
    }

    let exponent = magnitude >> 23
    if exponent < 102
    {
        return sign
    }

    // A subnormal half has a fixed exponent, so its mantissa drops more bits.
    let isNormal = exponent >= 113
    let shift    = isNormal ? 13_u32 : 126 - exponent
    let mantissa = isNormal ? magnitude - (112_u32 << 23) : (magnitude & 0x7F_FFFF) | 0x80_0000
    let halfway  = 1_u32 << (shift - 1)
    let dropped  = mantissa & ((1_u32 << shift) - 1)
    var result   = mantissa >> shift
    if dropped > halfway or (dropped == halfway and (result & 1) != 0)
    {
        result += 1
    }

    return sign | cast(u16, result)
}
