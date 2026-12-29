#global namespace Maya

using Core, Core.Math

private struct ShaderInput
{
    property: string = ""
    source:   Plug
}

// A file texture as one shader input reads it.
struct FileMap
{
    map:     Obj.MaterialMap
    wrapS:   TextureWrap = .Repeat
    wrapT:   TextureWrap = .Repeat
    gain:    Vector3     = {1, 1, 1}
    chooser: string      = ""     // Node that picks the UV set of each mesh, empty for the first set.
}

// A material slot whose UV set a chooser node picks.
struct UvLink
{
    material: u32
    slot:     TextureSlot
    chooser:  string = ""
}

// Resolves each shader's immediate inputs once. Texture paths share the standard scene image loader.
struct MaterialResolver
{
    graph:   *const MaterialGraph
    files:   Obj.FileLocator
    images:  Obj.MapImages
    indices: Array!{u32}
    degrees: f32 = 1
    links:   Array!{UvLink}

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
            .noteInputs(scene, cast(u32, node))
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

    // Names the connected shader inputs that no texture slot or factor can carry.
    private mtd const noteInputs(scene: *Scene, node: u32)
    {
        let name = .graph.shaders[node].name
        for ref input in .inputs[node]
        {
            if isOmittedInput(input.property, input.source.attribute)
            {
                let note = Format.toString("Maya % input of shader %", input.property, name)
                scene.noteIgnored(note.toString())
            }
        }
    }

    private mtd addTextures(scene: *Scene, node: u32, material: *Material) fail
    {
        var roughness, metallic: FileMap
        let shader = ref .graph.shaders[node]
        let index  = cast(u32, scene.materials.count)
        for ref input in .inputs[node]
        {
            let role = mapRole(input.property, input.source.attribute)
            if role == .None
            {
                continue
            }

            let file = .textureMap(scene, input.source, role)
            if file.map.name.isEmpty()
            {
                let note = Format.toString("Maya shading graph into % of shader %", input.property, shader.name)
                scene.noteIgnored(note.toString())
                continue
            }

            switch role
            {
            case .Roughness, .Shininess:
                roughness = file
                continue

            case .Metallic:
                metallic = file
                continue

            default:
                break
            }

            var map     = file.map
            var texture = .images.load(scene, ref .files, ref map)
            if not texture.isPresent()
            {
                noteMissing(scene, map.name)
                continue
            }

            texture = .images.wrapped(scene, texture, file.wrapS, file.wrapT)
            let slot = map.slot()
            material.setTexture(slot, texture)
            .addLink(index, slot, file.chooser)
            let gain = file.gain
            switch role
            {
            case .BaseColor:
                let weight = Math.clamp(shader.weight, 0, 1)
                material.baseColor = {weight * gain.x, weight * gain.y, weight * gain.z, material.baseColor.w}

            case .SpecularColor:
                material.specular.color = gain

            case .Emissive:
                material.emissive = gain

            case .Opacity:
                material.alphaMode   = .Blend
                material.baseColor.w = 1

            case .Normal:
                material.normalScale = map.normalScale

            case .Clearcoat:
                material.clearcoat.factor = 1

            case .ClearcoatRoughness:
                material.clearcoat.roughness = 1

            default:
                break
            }

            if gain != Vector3.One and
               role != .BaseColor and
               role != .SpecularColor and
               role != .Emissive
            {
                scene.noteIgnored("Maya file color gain on a data texture")
            }
        }

        if roughness.map.name.isEmpty() and metallic.map.name.isEmpty()
        {
            return
        }

        let roughnessMap = roughness.map.name.isEmpty() ? null : ref roughness.map
        let metallicMap  = metallic.map.name.isEmpty() ? null : ref metallic.map
        var texture      = .images.loadSurface(scene, ref .files, roughnessMap, metallicMap, shader.shininess)
        if not texture.isPresent()
        {
            noteMissing(scene, roughness.map.name.isEmpty() ? metallic.map.name : roughness.map.name)
            return
        }

        let used = roughnessMap ? ref roughness : ref metallic
        if roughnessMap and
           metallicMap and
           (roughness.wrapS != metallic.wrapS or
            roughness.wrapT != metallic.wrapT or
            roughness.chooser != metallic.chooser or
            roughness.map.transform.scale != metallic.map.transform.scale or
            roughness.map.transform.offset != metallic.map.transform.offset or
            roughness.map.transform.rotation.radians != metallic.map.transform.rotation.radians)
        {
            scene.noteIgnored("Maya separate coordinates of roughness and metalness textures")
        }

        if roughness.gain != Vector3.One or metallic.gain != Vector3.One
        {
            scene.noteIgnored("Maya file color gain on a data texture")
        }

        texture = .images.wrapped(scene, texture, used.wrapS, used.wrapT)
        material.setTexture(.MetallicRoughness, texture)
        .addLink(index, .MetallicRoughness, used.chooser)
        if roughnessMap
        {
            material.roughness = 1
        }

        if metallicMap
        {
            material.metallic = 1
        }
    }

    private mtd addLink(material: u32, slot: TextureSlot, chooser: string)
    {
        if chooser.count != 0
        {
            .links.add({material, slot, chooser})
        }
    }

    private mtd const textureMap(scene: *Scene, source: Plug, role: Obj.MapRole)->FileMap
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

        var result = FileMap{map: {role: mapRole, name: file.file, normalScale: normalScale, channel: outputChannel(output)}}
        var uv     = .input(sourceIndex, ["uv", "uvCoord"])
        var placed = sourceIndex
        let place  = .graph.find(uv.node)
        if place != Missing and .graph.shaders[place].kind == .Place2D
        {
            placed = place
            uv     = .input(place, ["uv", "uvCoord"])
        }

        if uv.attribute == "ouv" or uv.attribute == "outUv"
        {
            result.chooser = uv.node
        }

        let placement = ref .graph.shaders[placed]
        result.map.transform = placementTransform(placement, .degrees)
        result.map.clamp     = not placement.wrapU and not placement.wrapV
        result.wrapS         = wrapMode(placement.wrapU, placement.mirrorU)
        result.wrapT         = wrapMode(placement.wrapV, placement.mirrorV)
        result.gain          = file.colorGain
        noteFileSettings(scene, file, placement, mapRole)

        // A tiled image keeps its first tile, which every coordinate outside it repeats.
        if file.tilingMode != 0 or Utf8.indexOf(file.file, "<UDIM>") != Swag.U64.Max
        {
            var first = String.from(file.file)
            first.replace("<UDIM>", "1001")
            result.map.name = #move first
            scene.noteIgnored("Maya UDIM and UV tiles after the first")
        }

        return result
    }
}

private func noteMissing(scene: *Scene, name: String)
{
    let note = Format.toString("Maya texture file % missing or unreadable", name)
    scene.noteIgnored(note.toString())
}

private func noteFileSettings(scene: *Scene, file, placement: *const Shader, role: Obj.MapRole)
{
    if file.framing or placement.framing
    {
        scene.noteIgnored("Maya texture coverage, frame placement and stagger")
    }

    if file.colorOffset != Vector3.Zero or file.alphaGain != 1 or file.alphaOffset != 0
    {
        scene.noteIgnored("Maya file color offset and alpha gain or offset")
    }

    if file.sequence
    {
        scene.noteIgnored("Maya file image sequences")
    }

    // A slot fixes its encoding: color slots are sRGB and every other one linear.
    let isColor = role == .BaseColor or role == .SpecularColor or role == .Emissive
    let isSrgb  = Utf8.startsWith(file.colorSpace, "sRGB")
    let isData  = file.colorSpace == "Raw" or Utf8.startsWith(file.colorSpace, "scene-linear")
    if (isColor and isData) or (not isColor and isSrgb)
    {
        let note = Format.toString("Maya color space % of texture %", file.colorSpace, file.name)
        scene.noteIgnored(note.toString())
    }
}

private func wrapMode(wrap, mirror: bool)->TextureWrap
    => not wrap ? .ClampToEdge : mirror ? .MirroredRepeat : .Repeat

// Maya turns coordinates around the center of the tile, then repeats and offsets them, with V up.
private func placementTransform(node: *const Shader, degrees: f32)->TextureTransform
{
    let angle   = cast(f64, node.rotateUv * degrees) * (Math.ConstF64.Pi / 180)
    let cosine  = Math.cos(angle)
    let sine    = Math.sin(angle)
    let scaleU  = cast(f64, node.repeat.x)
    let scaleV  = cast(f64, node.repeat.y)
    var result  = TextureTransform.ofAxes(scaleU * cosine, scaleU * sine, -scaleV * sine, scaleV * cosine)
    let centerU = 0.5 * (cosine + sine)
    let centerV = 0.5 * (cosine - sine)
    result.offset = {cast(f32, node.offset.x + scaleU * (0.5 - centerU)),
                     cast(f32, 1 - node.offset.y - scaleV * (0.5 + centerV))}
    return result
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
    case "c", "color", "bc", "baseColor", "base_color", "oc", "outColor": return .BaseColor
    case "sc", "specularColor", "specular_color":                         return .SpecularColor
    case "ic", "incandescence", "emissionColor", "emission_color":        return .Emissive
    case "opacity":                                                       return .Opacity
    case "it", "transparency", "ot", "outTransparency":                   return output == "ot" or output == "outTransparency" ? .Opacity : .None
    case "n", "normal", "normalCamera", "nCamera", "normal_camera":       return .Normal
    case "roughness", "sr", "specularRoughness", "specular_roughness", "ec", "eccentricity": return .Roughness
    case "coat":                                                          return .Clearcoat
    case "coatRoughness", "coat_roughness":                               return .ClearcoatRoughness
    case "metalness", "metallic":                                         return .Metallic
    case "cp", "cosinePower":                                             return .Shininess
    default:                                                              return .None
    }
}

// Inputs that change the look of a surface and have no texture slot here.
private func isOmittedInput(input, output: string)->bool
{
    switch input
    {
    case "base", "dc", "diffuse", "specular", "transmission",
         "transmissionColor", "sheen", "sheenColor", "subsurface",
         "subsurfaceColor", "coatColor", "coatNormal", "emission", "specularIOR":
        return true

    case "it", "transparency": return mapRole(input, output) == .None
    default: return false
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
