#global namespace Maya

using Core, Core.Math

private struct ShaderInput
{
    property: string = ""
    source:   Plug
}

// Resolves each shader's immediate inputs once. Texture paths share the standard scene image loader.
struct MaterialResolver
{
    graph:   *const MaterialGraph
    files:   Obj.FileLocator
    images:  Obj.MapImages
    indices: Array!{u32}

    private inputs: Array!{Array!{ShaderInput}}
}

impl MaterialResolver
{
    mtd publish(scene: *Scene) fail
    {
        let graph = .graph
        if graph.shaders.isEmpty()
        {
            return
        }

        .inputs.resize(graph.shaders.count)
        .indices.resize(graph.shaders.count)
        .indices.fill(NoMaterial)
        for ref connection in graph.connections
        {
            let node = graph.find(connection.destination.node)
            if node != Missing
            {
                .inputs[node].add({connection.destination.attribute, connection.source})
            }
        }

        for ref shader, node in graph.shaders where isSurface(shader.kind)
        {
            try checkImportCancellation("Maya")
            var material = shader.material()
            if not .files.baseDirectory.isEmpty()
            {
                try .addTextures(scene, cast(u32, node), ref material)
            }

            .indices[node] = cast(u32, scene.materials.count)
            scene.materials.add(#move material)
        }
    }

    mtd const input(node: u32, names: [..] const string)->Plug
    {
        for index in reversed(.inputs[node].count)
        {
            let item = ref .inputs[node][index]
            if Slice.contains(names, item.property)
            {
                return item.source
            }
        }

        return {}
    }

    private mtd addTextures(scene: *Scene, node: u32, material: *Material) fail
    {
        var roughness, metallic: Obj.MaterialMap
        let shader = ref .graph.shaders[node]
        for ref input in .inputs[node]
        {
            let role = mapRole(input.property, input.source.attribute)
            if role == .None
            {
                continue
            }

            let map = .textureMap(input.source, role)
            if map.name.isEmpty()
            {
                continue
            }

            switch role
            {
            case .Roughness, .Shininess:
                roughness = map
                continue

            case .Metallic:
                metallic = map
                continue

            default:
                break
            }

            let texture = .images.load(scene, ref .files, ref map)
            if not texture.isPresent()
            {
                continue
            }

            material.setTexture(map.slot(), texture)
            switch role
            {
            case .BaseColor:
                let weight = Math.clamp(shader.weight, 0, 1)
                material.baseColor = {weight, weight, weight, material.baseColor.w}

            case .SpecularColor:
                material.specular.color = {1, 1, 1}

            case .Emissive:
                material.emissive = {1, 1, 1}

            case .Opacity:
                material.alphaMode   = .Blend
                material.baseColor.w = 1

            case .Normal:
                material.normalScale = map.normalScale

            default:
                break
            }
        }

        if not roughness.name.isEmpty() or not metallic.name.isEmpty()
        {
            let roughnessMap = roughness.name.isEmpty() ? null : ref roughness
            let metallicMap  = metallic.name.isEmpty() ? null : ref metallic
            let texture      = .images.loadSurface(scene, ref .files, roughnessMap, metallicMap, shader.shininess)
            if texture.isPresent()
            {
                material.setTexture(.MetallicRoughness, texture)
                if roughnessMap
                {
                    material.roughness = 1
                }

                if metallicMap
                {
                    material.metallic = 1
                }
            }
        }
    }

    private mtd const textureMap(source: Plug, role: Obj.MapRole)->Obj.MaterialMap
    {
        var sourceIndex = .graph.find(source.node)
        if sourceIndex == Missing
        {
            return {}
        }

        var normalScale = 1_f32
        var output      = source.attribute
        var mapRole     = role
        let sourceNode  = ref .graph.shaders[sourceIndex]
        if role == .Normal and sourceNode.kind == .Bump2D
        {
            if sourceNode.bumpMode != 0 and sourceNode.bumpMode != 1
            {
                return {}
            }

            let file = .input(sourceIndex, ["bv", "bumpValue"])
            sourceIndex = .graph.find(file.node)
            if sourceIndex == Missing
            {
                return {}
            }

            output      = file.attribute
            normalScale = Math.max(sourceNode.bumpDepth, 0)
            mapRole     = sourceNode.bumpMode == 0 ? .Bump : .Normal
        }

        let file = ref .graph.shaders[sourceIndex]
        if file.kind != .File or file.file.isEmpty()
        {
            return {}
        }

        var map       = Obj.MaterialMap{role: mapRole, name: file.file, normalScale: normalScale, channel: outputChannel(output)}
        let placement = .input(sourceIndex, ["uv", "uvCoord"])
        let place     = .graph.find(placement.node)
        if place != Missing and .graph.shaders[place].kind == .Place2D
        {
            let uv = ref .graph.shaders[place]
            map.transform.scale  = uv.repeat
            map.transform.offset = {uv.offset.x, 1 - uv.repeat.y - uv.offset.y}
            map.clamp = not uv.wrapU and not uv.wrapV
        }

        return map
    }
}

private func isSurface(kind: ShaderKind)->bool
    => kind == .Lambert or
       kind == .Blinn or
       kind == .Phong or
       kind == .PhongE or
       kind == .StandardSurface or
       kind == .Surface

private func mapRole(input, output: string)->Obj.MapRole
{
    switch input
    {
    case "c", "color", "bc", "baseColor", "oc", "outColor": return .BaseColor
    case "sc", "specularColor":                             return .SpecularColor
    case "ic", "incandescence", "emissionColor":            return .Emissive
    case "opacity":                                         return .Opacity
    case "it", "transparency", "ot", "outTransparency":     return output == "ot" or output == "outTransparency" ? .Opacity : .None
    case "n", "normal", "normalCamera", "nCamera":          return .Normal
    case "roughness", "sr", "specularRoughness", "ec", "eccentricity": return .Roughness
    case "metalness", "metallic":                           return .Metallic
    case "cp", "cosinePower":                               return .Shininess
    default:                                                return .None
    }
}

private func outputChannel(output: string)->Obj.MapChannel
{
    switch output
    {
    case "oar", "oa", "outAlpha", "ot", "outTransparency": return .Alpha
    case "ocr", "outColorR": return .Red
    case "ocg", "outColorG": return .Green
    case "ocb", "outColorB": return .Blue
    default: return .Default
    }
}
