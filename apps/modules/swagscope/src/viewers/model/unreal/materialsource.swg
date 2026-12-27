#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

enum SurfaceInput: u32
{
    BaseColor
    Normal
    Roughness
    Metallic
    Occlusion
    Emissive
    Opacity
    OpacityMask
    Packed
    Unknown
}

const SurfaceInputCount = cast(u32, SurfaceInput.Packed) + 1

struct SurfaceValue
{
    texture:    String
    factor:     Vector4 = {1, 1, 1, 1}
    transform:  Prism.TextureTransform
    coordinate: u32
    channel:    u32
    present:    bool
}

struct SurfaceSource
{
    values:      [SurfaceInputCount] SurfaceValue
    alphaMode:   Prism.AlphaMode
    cutoff:      f32 = 0.33333
    doubleSided: bool
    unlit:       bool
    approximate: bool
}

private struct Parameter
{
    name:  String
    value: SurfaceValue
}

private struct MaterialParameters
{
    samples: Array!{Parameter}
    scalars: Array!{Parameter}
    colors:  Array!{Parameter}
}

#[Swag.EnumFlags]
private enum SurfaceSetting: u8
{
    None     = 0
    Blend    = 1 << 0
    TwoSided = 1 << 1
    Cutoff   = 1 << 2
    Shading  = 1 << 3
}

private struct SurfaceSettings
{
    known:       SurfaceSetting
    alphaMode:   Prism.AlphaMode
    cutoff:      f32 = 0.33333
    doubleSided: bool
    unlit:       bool
}

func isSurfaceClass(name: string)->bool
{
    return name == "Material" or
           name == "MaterialInstanceConstant" or
           name == "MaterialInstance" or
           name == "MaterialInstanceDynamic"
}

// Converts the authored PBR inputs and inherited material-instance parameters.
func readSurface(root: string, package: *const Package, object: ObjectExport)->SurfaceSource fail
{
    var parameters: MaterialParameters
    var settings:   SurfaceSettings
    var result = try readSurfaceObject(root, package, object, ref parameters, ref settings, 0)
    result.alphaMode   = settings.alphaMode
    result.cutoff      = settings.cutoff
    result.doubleSided = settings.doubleSided
    result.unlit       = settings.unlit
    return #move result
}

private func readSurfaceObject(root: string, package: *const Package, object: ObjectExport, parameters: *MaterialParameters, settings: *SurfaceSettings, depth: u32)->SurfaceSource fail
{
    if depth >= 16
    {
        fail UnsupportedFormatError{"Unreal material inheritance exceeds the preview limit."}
    }

    let name   = package.className(object)
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property = Property{}
    if name != "Material" and isSurfaceClass(name)
    {
        var parent = 0_s32
        while try package.readProperty(ref reader, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "Parent":                 parent = try value.number!{s32}()
            case "TextureParameterValues": try readParameterArray(package, ref value, ref parameters.samples, .Texture)
            case "ScalarParameterValues":  try readParameterArray(package, ref value, ref parameters.scalars, .Scalar)
            case "VectorParameterValues":  try readParameterArray(package, ref value, ref parameters.colors, .Color)
            case "BasePropertyOverrides":  try readOverrides(package, ref value, settings)
            default:                       break
            }
        }

        if parent > 0 and cast(u64, parent) <= package.exports.count
        {
            return try readSurfaceObject(root, package, package.exports[cast(u64, parent - 1)], parameters, settings, depth + 1)
        }

        let parentPath = package.importPath(parent)
        if Utf8.startsWith(parentPath, "/Game/")
        {
            let loaded = catch Package.load(try projectAsset(root, parentPath)) { return fallbackSurface(parameters); }
            for item in loaded.exports where isSurfaceClass(loaded.className(item))
            {
                return try readSurfaceObject(root, ref loaded, item, parameters, settings, depth + 1)
            }
        }

        return fallbackSurface(parameters)
    }

    if name != "Material"
    {
        fail UnsupportedFormatError{"Unsupported Unreal material asset class."}
    }

    var result: SurfaceSource
    try readMaterialInputs(package, ref reader, parameters, settings, ref result)

    // Newer editor packages store material inputs in a related export.
    for editor in package.exports where package.className(editor) == "MaterialEditorOnlyData"
    {
        var properties = try package.objectData(editor)
        try package.beginObjectProperties(ref properties)
        try readMaterialInputs(package, ref properties, parameters, settings, ref result)
        break
    }

    // Disconnected graph inputs use Unreal's defaults. Look for useful texture
    // parameters when a connected expression could not be reduced to PBR.
    if result.approximate
    {
        try addDefaultSamples(package, parameters)
        let fallback = fallbackSurface(parameters)
        for slot in cast(u32, SurfaceInput.Packed)
        {
            if not result.values[slot].present and fallback.values[slot].present
            {
                result.values[slot] = fallback.values[slot]
            }
        }
    }

    return #move result
}

private func addDefaultSamples(package: *const Package, parameters: *MaterialParameters) fail
{
    for object in package.exports where Utf8.startsWith(package.className(object), "MaterialExpressionTextureSample")
    {
        var entry: Parameter
        var reader = try package.objectData(object)
        try package.beginObjectProperties(ref reader)
        var property = Property{}
        while try package.readProperty(ref reader, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "Texture":       entry.value.texture = package.importPath(try value.number!{s32}())
            case "ParameterName": entry.name = String.toLower(try package.readNumberedName(ref value), .Unicode)
            default:              break
            }
        }

        if not entry.value.texture.isEmpty() and (entry.name.isEmpty() or not findParameter(parameters.samples.toSlice(), entry.name))
        {
            entry.value.present = true
            parameters.samples.add(#move entry)
        }
    }
}

private enum ParameterKind
{
    Texture
    Scalar
    Color
}

private func readParameterArray(package: *const Package, reader: *Archive, list: *Array!{Parameter}, kind: ParameterKind) fail
{
    let count = try package.beginStructArray(reader, 4096)
    for count
    {
        var parameter: Parameter
        var property = Property{}
        while try package.readProperty(reader, ref property)
        {
            var value = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "ParameterInfo":
                var info = Property{}
                while try package.readProperty(ref value, ref info)
                {
                    if package.name(info.nameIndex) == "Name"
                    {
                        var data = Archive{bytes: info.data}
                        parameter.name = String.toLower(try package.readNumberedName(ref data), .Unicode)
                    }
                }

            case "ParameterName":
                parameter.name = String.toLower(try package.readNumberedName(ref value), .Unicode)

            case "ParameterValue":
                switch kind
                {
                case .Texture:
                    parameter.value.texture = package.importPath(try value.number!{s32}())
                    parameter.value.present = not parameter.value.texture.isEmpty()

                case .Scalar:
                    let amount = try finiteFloat(ref value)
                    parameter.value = {factor: {amount, amount, amount, amount}, present: true}

                case .Color:
                    parameter.value = {factor: try linearColor(ref value), present: true}
                }

            default:
                break
            }
        }

        if parameter.value.present and
           not parameter.name.isEmpty() and
           not findParameter(list.toSlice(), parameter.name)
        {
            list.add(#move parameter)
        }
    }
}

private func readOverrides(package: *const Package, reader: *Archive, settings: *SurfaceSettings) fail
{
    var values: SurfaceSettings
    var mask:   u32
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "bOverride_BlendMode":
            if property.truth
            {
                mask |= 1
            }

        case "bOverride_TwoSided":
            if property.truth
            {
                mask |= 2
            }

        case "bOverride_OpacityMaskClipValue":
            if property.truth
            {
                mask |= 4
            }

        case "bOverride_ShadingModel":
            if property.truth
            {
                mask |= 8
            }

        case "BlendMode":
            values.alphaMode = try readBlendMode(package, ref value)

        case "TwoSided":
            values.doubleSided = property.truth

        case "OpacityMaskClipValue":
            values.cutoff = Math.saturate(try finiteFloat(ref value))

        case "ShadingModel":
            values.unlit = (try package.readNumberedName(ref value)) == "MSM_Unlit"

        default:
            break
        }
    }

    if mask & 1 and not settings.known.has(.Blend)
    {
        settings.alphaMode = values.alphaMode
        settings.known     |= .Blend
    }

    if mask & 2 and not settings.known.has(.TwoSided)
    {
        settings.doubleSided = values.doubleSided
        settings.known       |= .TwoSided
    }

    if mask & 4 and not settings.known.has(.Cutoff)
    {
        settings.cutoff = values.cutoff
        settings.known  |= .Cutoff
    }

    if mask & 8 and not settings.known.has(.Shading)
    {
        settings.unlit = values.unlit
        settings.known |= .Shading
    }
}

private func readMaterialInputs(package: *const Package, reader: *Archive, parameters: *MaterialParameters, settings: *SurfaceSettings, result: *SurfaceSource) fail
{
    var property = Property{}
    while try package.readProperty(reader, ref property)
    {
        var value = Archive{bytes: property.data}
        let name  = package.name(property.nameIndex)
        switch name
        {
        case "BlendMode":
            if not settings.known.has(.Blend)
            {
                settings.known     |= .Blend
                settings.alphaMode = try readBlendMode(package, ref value)
            }

        case "TwoSided":
            if not settings.known.has(.TwoSided)
            {
                settings.known       |= .TwoSided
                settings.doubleSided = property.truth
            }

        case "OpacityMaskClipValue":
            if not settings.known.has(.Cutoff)
            {
                settings.known  |= .Cutoff
                settings.cutoff = Math.saturate(try finiteFloat(ref value))
            }

        case "ShadingModel":
            if not settings.known.has(.Shading)
            {
                settings.known |= .Shading
                settings.unlit = (try package.readNumberedName(ref value)) == "MSM_Unlit"
            }

        default:
            let slot = surfaceInput(name)
            if slot != .Unknown
            {
                let parsed = catch readMaterialInput(package, property.data, parameters, slot) { result.approximate = true; continue; }
                if parsed.present
                {
                    result.values[cast(u32, slot)] = parsed
                }
                else
                {
                    result.approximate = true
                }
            }
            else if name == "MaterialAttributes" or name == "FrontMaterial"
            {
                result.approximate = true
            }
        }
    }
}

private func surfaceInput(name: string)->SurfaceInput
{
    switch name
    {
    case "BaseColor":        return .BaseColor
    case "Normal":           return .Normal
    case "Roughness":        return .Roughness
    case "Metallic":         return .Metallic
    case "AmbientOcclusion": return .Occlusion
    case "EmissiveColor":    return .Emissive
    case "Opacity":          return .Opacity
    case "OpacityMask":      return .OpacityMask
    default:                 return .Unknown
    }
}

private func readBlendMode(package: *const Package, reader: *Archive)->Prism.AlphaMode fail
{
    let mode = try package.readNumberedName(reader)
    switch mode.toString()
    {
    case "BLEND_Masked": return .Mask

    case "BLEND_Translucent", "BLEND_Additive", "BLEND_Modulate",
         "BLEND_AlphaComposite", "BLEND_AlphaHoldout":
        return .Blend

    default: return .Opaque
    }
}

private func readMaterialInput(package: *const Package, bytes: [..] const u8, parameters: *MaterialParameters, slot: SurfaceInput)->SurfaceValue fail
{
    var reader = Archive{bytes: bytes}
    let index  = try reader.number!{s32}()
    if index != 0
    {
        var steps = 0_u32
        return try readSignal(package, bytes, parameters, 0, ref steps)
    }

    if bytes.count >= 44
    {
        try reader.skip(32)
        if try reader.number!{u32}()
        {
            if slot == .BaseColor or slot == .Emissive
            {
                if bytes.count == 56
                {
                    return {factor: try linearColor(ref reader), present: true}
                }

                let blue  = try reader.number!{u8}()
                let green = try reader.number!{u8}()
                let red   = try reader.number!{u8}()
                let alpha = try reader.number!{u8}()
                let value = Pixel.Color{r: red, g: green, b: blue, a: alpha}
                return {factor: value.toLinear(), present: true}
            }

            if slot != .Normal
            {
                let amount = try finiteFloat(ref reader)
                return {factor: {amount, amount, amount, amount}, present: true}
            }
        }
    }

    return {}
}

private func readSignal(package: *const Package, bytes: [..] const u8, parameters: *MaterialParameters, depth: u32, steps: *u32)->SurfaceValue fail
{
    if bytes.count < 4 or depth >= 32 or deref steps >= 1024
    {
        return {}
    }

    deref steps += 1
    let reference = Math.readLittleEndian!{s32}(bytes, 0)
    if reference <= 0 or cast(u64, reference) > package.exports.count
    {
        return {}
    }

    let item = package.exports[cast(u64, reference - 1)]
    let kind = package.className(item)
    if kind == "MaterialExpressionMaterialFunctionCall" or kind == "MaterialExpressionVertexColor"
    {
        return {}
    }

    var reader = try package.objectData(item)
    try package.beginObjectProperties(ref reader)
    var name:    String
    var texture: String
    var factor:  Vector4 = {0, 0, 0, 1}
    let multiply         = kind == "MaterialExpressionMultiply"
    let lerp             = kind == "MaterialExpressionLinearInterpolate"
    let binary           = multiply or lerp or kind == "MaterialExpressionAdd" or kind == "MaterialExpressionSubtract"
    var a, b, alpha, input, coordinates: [..] const u8 = []
    var constantA        = 0_f32
    var constantB        = multiply ? 1_f32 : 0_f32
    var constantAlpha    = 0.5_f32
    var channel          = 0_u32
    var property         = Property{}
    while try package.readProperty(ref reader, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "ParameterName":
            name = String.toLower(try package.readNumberedName(ref value), .Unicode)

        case "Texture":
            texture = package.importPath(try value.number!{s32}())

        case "DefaultValue", "Constant":
            if property.data.count == 16
            {
                factor = try linearColor(ref value)
            }

            if property.data.count == 4 and kind == "MaterialExpressionScalarParameter"
            {
                let amount = try finiteFloat(ref value)
                factor = {amount, amount, amount, amount}
            }

        case "R":
            if property.data.count == 4
            {
                factor.x = try finiteFloat(ref value)
            }

        case "G":
            if property.data.count == 4
            {
                factor.y = try finiteFloat(ref value)
            }
            else if property.truth
            {
                channel = 1
            }

        case "B":
            if binary
            {
                b = property.data
            }
            else if property.data.count == 4
            {
                factor.z = try finiteFloat(ref value)
            }
            else if property.truth
            {
                channel = 2
            }

        case "A":
            if binary
            {
                a = property.data
            }
            else if property.data.count == 4
            {
                factor.w = try finiteFloat(ref value)
            }
            else if property.truth
            {
                channel = 3
            }

        case "Alpha":
            alpha = property.data

        case "Input", "Declaration":
            input = property.data

        case "Coordinates":
            coordinates = property.data

        case "ConstA":
            constantA = try finiteFloat(ref value)

        case "ConstB":
            constantB = try finiteFloat(ref value)

        case "ConstAlpha":
            constantAlpha = try finiteFloat(ref value)

        default:
            break
        }
    }

    if Utf8.startsWith(kind, "MaterialExpressionTextureSample")
    {
        if let override = findParameter(parameters.samples.toSlice(), name)
        {
            texture = override.value.texture
        }

        if not Utf8.startsWith(texture, "/Game/")
        {
            return {}
        }

        var result = SurfaceValue{texture: texture, present: true}
        let output = bytes.count >= 8 ? Math.readLittleEndian!{u32}(bytes, 4) : 0_u32
        result.channel = output >= 1 and output <= 4 ? output - 1 : 0
        if coordinates.count >= 4
        {
            try readTextureCoordinates(package, Math.readLittleEndian!{s32}(coordinates, 0), ref result)
        }

        return #move result
    }

    if kind == "MaterialExpressionScalarParameter" or kind == "MaterialExpressionVectorParameter"
    {
        let list = kind == "MaterialExpressionScalarParameter" ? parameters.scalars.toSlice() : parameters.colors.toSlice()
        if let override = findParameter(list, name)
        {
            factor = override.value.factor
        }

        return {factor: factor, present: true}
    }

    if kind == "MaterialExpressionConstant" or
       kind == "MaterialExpressionConstant2Vector" or
       kind == "MaterialExpressionConstant3Vector" or
       kind == "MaterialExpressionConstant4Vector"
    {
        if kind == "MaterialExpressionConstant"
        {
            factor = {factor.x, factor.x, factor.x, factor.x}
        }

        return {factor: factor, present: true}
    }

    if kind == "MaterialExpressionComponentMask" or
       kind == "MaterialExpressionReroute" or
       kind == "MaterialExpressionNamedRerouteDeclaration" or
       kind == "MaterialExpressionNamedRerouteUsage" or
       kind == "MaterialExpressionOneMinus"
    {
        var result = try readSignal(package, input, parameters, depth + 1, steps)
        if kind == "MaterialExpressionComponentMask"
        {
            if result.texture.isEmpty()
            {
                let values = [result.factor.x, result.factor.y, result.factor.z, result.factor.w]
                return result.present ? uniform(values[channel]) : result
            }

            result.channel = channel
        }
        else if kind == "MaterialExpressionOneMinus"
        {
            if not result.texture.isEmpty()
            {
                return {}
            }

            result.factor = Vector4{1, 1, 1, 1} - result.factor
        }

        return #move result
    }

    if binary
    {
        var left  = try readOperand(package, a, constantA, parameters, depth + 1, steps)
        var right = try readOperand(package, b, constantB, parameters, depth + 1, steps)
        if not left.present or not right.present
        {
            return {}
        }

        if multiply and (left.texture.isEmpty() or right.texture.isEmpty())
        {
            if left.texture.isEmpty()
            {
                swap(ref left, ref right)
            }

            left.factor *= right.factor
            return #move left
        }

        if lerp
        {
            let weight = try readOperand(package, alpha, constantAlpha, parameters, depth + 1, steps)
            if not weight.present or not weight.texture.isEmpty()
            {
                return {}
            }

            if weight.factor.x == 0 and
               weight.factor.y == 0 and
               weight.factor.z == 0 and
               weight.factor.w == 0
            {
                return #move left
            }

            if weight.factor.x == 1 and
               weight.factor.y == 1 and
               weight.factor.z == 1 and
               weight.factor.w == 1
            {
                return #move right
            }

            if left.texture.isEmpty() and right.texture.isEmpty()
            {
                left.factor += (right.factor - left.factor) * weight.factor
                return #move left
            }

            return {}
        }

        if left.texture.isEmpty() and right.texture.isEmpty()
        {
            if kind == "MaterialExpressionAdd"
            {
                left.factor += right.factor
            }
            else
            {
                left.factor -= right.factor
            }

            return #move left
        }
    }

    return {}
}

private func readOperand(package: *const Package, bytes: [..] const u8, defaultValue: f32, parameters: *MaterialParameters, depth: u32, steps: *u32)->SurfaceValue fail
{
    if bytes.count < 4 or not Math.readLittleEndian!{s32}(bytes, 0)
    {
        return uniform(defaultValue)
    }

    return try readSignal(package, bytes, parameters, depth, steps)
}

private func readTextureCoordinates(package: *const Package, index: s32, result: *SurfaceValue) fail
{
    if index <= 0 or cast(u64, index) > package.exports.count
    {
        return
    }

    let item = package.exports[cast(u64, index - 1)]
    if package.className(item) != "MaterialExpressionTextureCoordinate"
    {
        return
    }

    var source = try package.objectData(item)
    try package.beginObjectProperties(ref source)
    var property = Property{}
    while try package.readProperty(ref source, ref property)
    {
        var value = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "CoordinateIndex": result.coordinate = try value.count(63)
        case "UTiling":         result.transform.scale.x = try finiteFloat(ref value)
        case "VTiling":         result.transform.scale.y = try finiteFloat(ref value)
        default:                break
        }
    }
}

private func fallbackSurface(parameters: *const MaterialParameters)->SurfaceSource
{
    var result: SurfaceSource
    result.approximate = true
    for slot in SurfaceInputCount
    {
        var best = 0_u32
        for ref parameter in parameters.samples
        {
            let weight = samplePriority(cast(u32, slot), normalized(parameter.name), parameter.value.texture)
            if weight > best
            {
                best = weight
                result.values[slot] = parameter.value
            }
        }
    }

    let packed = ref result.values[cast(u32, SurfaceInput.Packed)]
    if packed.present
    {
        let rmo   = Utf8.endsWith(String.toLower(packed.texture, .Unicode), "_rmo")
        let slots = [SurfaceInput.Occlusion, SurfaceInput.Roughness, SurfaceInput.Metallic]
        for slot, i in slots
        {
            let value = ref result.values[cast(u32, slot)]
            if not value.present
            {
                deref value   = deref packed
                value.channel = cast(u32, rmo ? (i + 2) % 3 : i)
            }
        }
    }

    for ref entry in parameters.scalars
    {
        let name = normalized(entry.name)
        switch name.toString()
        {
        case "metallic", "metalic", "metalness":
            if not result.values[cast(u32, SurfaceInput.Packed)].present
            {
                result.values[cast(u32, SurfaceInput.Metallic)] = entry.value
            }

        case "roughness":
            if not result.values[cast(u32, SurfaceInput.Packed)].present
            {
                result.values[cast(u32, SurfaceInput.Roughness)] = entry.value
            }

        default:
            break
        }
    }

    if not result.values[cast(u32, SurfaceInput.BaseColor)].present
    {
        for ref entry in parameters.colors
        {
            let name = normalized(entry.name)
            if name == "basecolor" or name == "surfacecolor" or name == "tint" or name == "color"
            {
                result.values[cast(u32, SurfaceInput.BaseColor)] = entry.value
                break
            }
        }
    }

    return #move result
}

private func samplePriority(slot: u32, name, path: string)->u32
{
    if not Utf8.startsWith(path, "/Game/")
    {
        return 0
    }

    let texture = String.toLower(path, .Unicode)
    let detail  = Utf8.contains(name, "micro") or Utf8.contains(name, "detail") or Utf8.contains(name, "layer2")
    switch slot
    {
    case cast(u32, SurfaceInput.BaseColor):
        if name == "basetexture" or
           name == "basecolor" or
           name == "basecolortexture" or
           name == "albedo" or
           name == "diffuse"
        {
            return 100
        }

        if not detail and (Utf8.contains(name, "albedo") or Utf8.contains(name, "basecolor"))
        {
            return 75
        }

        if not detail and
           (Utf8.endsWith(texture, "_bc") or
            Utf8.endsWith(texture, "_b") or
            Utf8.endsWith(texture, "_d") or
            Utf8.endsWith(texture, "_albedo"))
        {
            return 30
        }

    case cast(u32, SurfaceInput.Normal):
        if not detail and Utf8.contains(name, "normal")
        {
            return 100
        }

        if not detail and (Utf8.endsWith(texture, "_n") or Utf8.endsWith(texture, "_normal"))
        {
            return 40
        }

    case cast(u32, SurfaceInput.Packed):
        if name == "ormtexture" or name == "orm"
        {
            return 100
        }

        if not detail and (Utf8.endsWith(texture, "_orm") or Utf8.endsWith(texture, "_rmo"))
        {
            return 70
        }

    case cast(u32, SurfaceInput.Roughness):
        if name == "roughnesstexture" or name == "roughnessmap" or name == "roughness"
        {
            return 100
        }

    case cast(u32, SurfaceInput.Metallic):
        if name == "metallictexture" or name == "metallicmap" or name == "metallic"
        {
            return 100
        }

    case cast(u32, SurfaceInput.Occlusion):
        if name == "ambientocclusion" or name == "aotexture"
        {
            return 100
        }

    case cast(u32, SurfaceInput.Emissive):
        if name == "emissive" or name == "emissivetexture" or name == "emissiontexture"
        {
            return 100
        }

        if not detail and Utf8.endsWith(texture, "_e")
        {
            return 30
        }

    case cast(u32, SurfaceInput.Opacity):
        if name == "opacitymask" or name == "opacitytexture" or name == "alphamap"
        {
            return 100
        }

    default:
        break
    }

    return 0
}

private func findParameter(list: [..] const Parameter, name: string)->maybe *const Parameter
{
    for ref parameter in list where parameter.name == name
    {
        return parameter
    }

    return null
}

private func normalized(name: string)->String
{
    var result: String
    for byte in cast([..] const u8, name)
    {
        if byte >= 'A'_u8 and byte <= 'Z'_u8
        {
            result += byte + ('a'_u8 - 'A'_u8)
        }
        else if (byte >= 'a'_u8 and byte <= 'z'_u8) or (byte >= '0'_u8 and byte <= '9'_u8)
        {
            result += byte
        }
    }

    return #move result
}

private func uniform(value: f32)->SurfaceValue => {factor: {value, value, value, value}, present: true}

private func finiteFloat(reader: *Archive)->f32 fail
{
    let value = try reader.float32()
    if not Math.isFinite(value)
    {
        fail InvalidFormatError{"Non-finite Unreal material parameter."}
    }

    return value
}

private func linearColor(reader: *Archive)->Vector4 fail
{
    return {try finiteFloat(reader), try finiteFloat(reader), try finiteFloat(reader), try finiteFloat(reader)}
}
