#global namespace Maya

using Core, Core.Math

enum ShaderKind
{
    None
    Group
    Lambert
    Blinn
    Phong
    PhongE
    StandardSurface
    Surface
    File
    Bump2D
    Place2D
}

func shaderKind(kind: string)->ShaderKind
{
    switch kind
    {
    case "shadingEngine", "SHAD":  return .Group
    case "lambert", "RLAM":        return .Lambert
    case "blinn", "RBLN":          return .Blinn
    case "phong", "RPHO":          return .Phong
    case "phongE", "RPHE":         return .PhongE
    case "standardSurface", "aiStandardSurface", "STDS": return .StandardSurface
    case "surfaceShader", "RSUR":  return .Surface
    case "file", "RTFT":           return .File
    case "bump2d", "RBUM":         return .Bump2D
    case "place2dTexture", "RPL2": return .Place2D
    default: return .None
    }
}

struct Shader
{
    kind: ShaderKind
    name: string = ""

    color:          Vector3 = {0.5, 0.5, 0.5}
    opacity:        Vector3 = {1, 1, 1}
    emissive:       Vector3
    specular:       Vector3 = {0.5, 0.5, 0.5}
    weight:         f32     = 0.8
    emission:       f32     = 1
    metallic:       f32
    roughness:      f32     = 0.5
    specularWeight: f32     = 1
    shininess:      f32     = 20
    ior:            f32     = 1.5
    coat:           f32
    coatRoughness:  f32     = 0.1
    transmission:   f32

    file:      String
    repeat:    Vector2 = {1, 1}
    offset:    Vector2
    wrapU:     bool    = true
    wrapV:     bool    = true
    bumpMode:  s64
    bumpDepth: f32     = 1
}

impl Shader
{
    func create(kind: ShaderKind, name: string)->Shader
    {
        var result = Shader{kind: kind, name: name}
        switch kind
        {
        case .Blinn: result.roughness = 0.3

        case .StandardSurface: result.color = {1, 1, 1}
            result.emissive  = {1, 1, 1}
            result.emission  = 0
            result.specular  = {1, 1, 1}
            result.roughness = 0.2

        case .Surface: result.color = {}
            result.weight = 1

        default: break
        }

        return result
    }

    mtd read!{T}(name: string, reader: *T) fail
    {
        let attribute = name.count != 0 and name[0] == '.' ? name[1 until] : name
        switch attribute
        {
        case "c", "color", "bc", "baseColor", "oc", "outColor": .color = try reader.vector3()
        case "it", "transparency", "ot", "outTransparency":     .opacity = Vector3{1, 1, 1} - try reader.vector3()
        case "opacity":                                         .opacity = try reader.vector3()
        case "base", "dc", "diffuse":                           .weight = try reader.number()
        case "ic", "incandescence", "emissionColor":            .emissive = try reader.vector3()
        case "emission":                                        .emission = try reader.number()
        case "sc", "specularColor":                             .specular = try reader.vector3()
        case "specular":                                        .specularWeight = try reader.number()
        case "metalness", "metallic":                           .metallic = try reader.number()
        case "r", "roughness", "sr", "specularRoughness", "ec", "eccentricity": .roughness = try reader.number()
        case "cp", "cosinePower":                               .shininess = try reader.number()
        case "ri", "refractiveIndex", "specularIOR":            .ior = try reader.number()
        case "coat":                                            .coat = try reader.number()
        case "coatRoughness":                                   .coatRoughness = try reader.number()
        case "transmission":                                    .transmission = try reader.number()
        case "ftn", "fileTextureName":                          .file = try reader.stringValue()
        case "re", "repeatUV":                                  .repeat = try reader.vector2()
        case "of", "offset":                                    .offset = try reader.vector2()
        case "wu", "wrapU":                                     .wrapU = try reader.boolean()
        case "wv", "wrapV":                                     .wrapV = try reader.boolean()
        case "bi", "bumpInterp":                                .bumpMode = try reader.integer()
        case "bd", "bumpDepth":                                 .bumpDepth = try reader.number()
        default:                                                try reader.skipArguments()
        }
    }

    mtd const material()->Material
    {
        let blend    = Math.clamp((.opacity.x + .opacity.y + .opacity.z) / 3, 0, 1)
        let base     = .color * Math.clamp(.weight, 0, 1)
        var material = Material{
            name: .name,
            baseColor: {base.x, base.y, base.z, blend},
            metallic: Math.clamp(.metallic, 0, 1),
            roughness: Math.clamp(.roughness, 0, 1),
            ior: Math.clamp(.ior, 1, 10),
            specular: {Math.clamp(.specularWeight, 0, 1), .specular},
            emissive: .emissive,
            emissiveStrength: Math.max(.emission, 0),
            clearcoat: {factor: Math.clamp(.coat, 0, 1), roughness: Math.clamp(.coatRoughness, 0, 1)},
            transmission: Math.clamp(.transmission, 0, 1),
            alphaMode: blend == 1 ? .Opaque : .Blend,
            unlit: .kind == .Surface}

        if .kind == .Phong
        {
            material.roughness = Obj.roughnessFromShininess(.shininess)
        }
        else if .kind == .Lambert
        {
            material.roughness       = 1
            material.specular.factor = 0
        }

        return material
    }
}
