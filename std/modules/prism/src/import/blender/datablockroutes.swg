#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math

// The stored value a data-block curve writes, and the scene properties that change with it.
struct DatablockRoute
{
    isValid: bool
    param:   u32
    paths:   Array!{AnimationPath}
}

private func route(param: ViewParam, paths: [..] const AnimationPath)->DatablockRoute
{
    var result = DatablockRoute{isValid: true, param: cast(u32, param)}
    result.paths.add(paths)
    return result
}

private func materialRoute(param: MaterialParam, paths: [..] const AnimationPath)->DatablockRoute
{
    var result = DatablockRoute{isValid: true, param: cast(u32, param)}
    result.paths.add(paths)
    return result
}

// A property that Blender also ignores for this kind of camera routes to no scene property.
func cameraRoute(path: string, source: ViewSource)->DatablockRoute
{
    let perspective = source.kind == 0
    switch path
    {
    case "lens":          return route(.Lens, perspective ? [.VerticalFov] : [])
    case "sensor_width":  return route(.SensorWidth, perspective ? [.VerticalFov] : [])
    case "sensor_height": return route(.SensorHeight, perspective ? [.VerticalFov] : [])
    case "shift_x":       return route(.ShiftX, [.XShift])
    case "shift_y":       return route(.ShiftY, [.YShift])
    case "clip_start":    return route(.ClipStart, [.NearPlane])
    case "clip_end":      return route(.ClipEnd, [.FarPlane])
    case "ortho_scale":
        return route(.OrthoScale, perspective ? [] : [AnimationPath.XMagnify, .YMagnify])
    default:              return {}
    }
}

func lightRoute(path: string, component: u64, source: ViewSource)->DatablockRoute
{
    let spot = source.kind == 2
    let area = source.kind == 4
    let disk = source.areaShape == 4 or source.areaShape == 5
    switch path
    {
    case "color":
        if component < 3
        {
            let channels = [ViewParam.Red, .Green, .Blue]
            return route(channels[component], [.LightColor])
        }

        return {}

    case "energy":           return route(.Energy, [.LightIntensity])
    case "exposure":         return route(.Exposure, [.LightIntensity])
    case "shadow_soft_size": return route(.Radius, source.kind == 0 or spot ? [.LightRadius] : [])
    case "spot_size":        return route(.SpotSize, spot ? [AnimationPath.InnerConeAngle, .OuterConeAngle] : [])
    case "spot_blend":       return route(.SpotBlend, spot ? [.InnerConeAngle] : [])
    case "angle":            return route(.SunAngle, source.kind == 1 ? [.AngularDiameter] : [])

    case "cutoff_distance":
        return route(.Cutoff, source.mode & (1 << 20) ? [.LightRange] : [])

    case "size", "size_y":
        // An area light emits the same flux whatever its size, so its intensity follows it.
        var result = route(path == "size" ? .AreaSize : .AreaSizeY, [])
        if area and disk
        {
            result.paths.add([AnimationPath.LightRadius, .LightIntensity])
        }
        else if area
        {
            result.paths.add([AnimationPath.LightWidth, .LightHeight, .LightIntensity])
        }

        return result

    default: return {}
    }
}

impl MaterialStore
{
    // Resolves a curve of a material, or of its node tree when `inTree` is set. Only the sockets
    // that the static conversion reads as constants can be animated.
    mtd const animationRoute(address: u64, path: string, component: u64, inTree: bool, scene: *Scene)->DatablockRoute fail
        where ends scene.ignoredExtensions
    {
        let record = try .document.record(try .document.requireBlock(address), "Material")
        let tree   = try .document.pointerIf(record, "nodetree")
        let nodes  = tree != 0 and try .document.numberIf(record, "use_nodes", 1) != 0
        if not inTree
        {
            // These fields only drive the surface of a material without nodes.
            if nodes
            {
                return {}
            }

            switch path
            {
            case "metallic":  return materialRoute(.Metallic, [.Metallic])
            case "roughness": return materialRoute(.Roughness, [.Roughness])

            case "diffuse_color":
                if component < 4
                {
                    let channels = [MaterialParam.BaseRed, .BaseGreen, .BaseBlue, .Alpha]
                    return materialRoute(channels[component], [.BaseColor])
                }

                return {}

            default: return {}
            }
        }

        let indexed = indexedPath(path, "nodes[\"")
        let inputs  = "inputs["
        let tail    = "].default_value"
        let text    = indexed.property.toString()
        if not nodes or not Utf8.startsWith(text, inputs) or not Utf8.endsWith(text, tail)
        {
            return {}
        }

        var inputIndex = 0_u64
        for index in inputs.count until text.count - tail.count
        {
            if text[index] < '0' or text[index] > '9' or inputIndex > 1024
            {
                return {}
            }

            inputIndex = inputIndex * 10 + (text[index] - '0')
        }

        let treeRecord = try .document.record(try .document.requireBlock(tree, record.owner), "bNodeTree")
        var graph      = ShaderGraph{document: .document}
        try graph.read(treeRecord)
        let surface = try graph.surface(treeRecord)
        if not surface.node
        {
            return {}
        }

        var shader     = try graph.record(surface.node, "bNode")
        let shaderType = try graph.nodeType(shader)
        var normalMap  = false
        if try .document.name(shader, try .document.field(shader, "name")) != indexed.name
        {
            // The only other constant that reaches the surface is the strength of its normal map.
            let normal = try graph.link(try graph.input(shader, "Normal"))
            if shaderType != "ShaderNodeBsdfPrincipled" or not normal.node
            {
                return {}
            }

            shader = try graph.record(normal.node, "bNode")
            if try graph.nodeType(shader) != "ShaderNodeNormalMap" or
               try .document.name(shader, try .document.field(shader, "name")) != indexed.name
            {
                return {}
            }

            normalMap = true
        }

        let socket = try graph.inputAt(shader, inputIndex)
        if not socket
        {
            return {}
        }

        if (try graph.link(socket)).node
        {
            scene.noteIgnored("Blender animation of linked material inputs")
            return {}
        }

        let name = try graph.socketName(socket)
        if normalMap
        {
            return name == "Strength" ? materialRoute(.NormalStrength, [.NormalScale]) : {}
        }

        let rgb = [MaterialParam.BaseRed, .BaseGreen, .BaseBlue]
        let glow = [MaterialParam.EmissionRed, .EmissionGreen, .EmissionBlue]
        if shaderType == "ShaderNodeEmission"
        {
            switch name.toString()
            {
            case "Strength": return materialRoute(.EmissionStrength, [.EmissiveStrength])

            case "Color":
                // Both the unlit base color and the emission follow this color.
                return component < 3 ? materialRoute(rgb[component], [AnimationPath.BaseColor, .Emissive]) : {}

            default: return {}
            }
        }

        if shaderType != "ShaderNodeBsdfPrincipled"
        {
            return {}
        }

        switch name.toString()
        {
        case "Base Color":
            return component < 3 ? materialRoute(rgb[component], [.BaseColor]) : {}

        case "Emission Color", "Emission":
            return component < 3 ? materialRoute(glow[component], [.Emissive]) : {}

        case "Alpha":                                  return materialRoute(.Alpha, [.BaseColor])
        case "Metallic":                               return materialRoute(.Metallic, [.Metallic])
        case "Roughness":                              return materialRoute(.Roughness, [.Roughness])
        case "IOR":                                    return materialRoute(.Ior, [.Ior])
        case "Emission Strength":                      return materialRoute(.EmissionStrength, [.EmissiveStrength])
        case "Transmission Weight", "Transmission":    return materialRoute(.Transmission, [.Transmission])
        case "Coat Weight", "Clearcoat":               return materialRoute(.Clearcoat, [.Clearcoat])
        case "Coat Roughness", "Clearcoat Roughness":  return materialRoute(.ClearcoatRoughness, [.ClearcoatRoughness])
        case "Specular IOR Level", "Specular":         return materialRoute(.Specular, [.Specular])
        default:                                       return {}
        }
    }
}
