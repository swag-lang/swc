#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

struct Plug
{
    node:      string = ""
    attribute: string = ""
}

impl Plug
{
    func parse(text: string)->Plug
    {
        let dot = Utf8.indexOf(text, '.')
        if dot == Swag.U64.Max
        {
            return {}
        }

        return {text[until dot], text[dot + 1 until]}
    }
}

struct Connection
{
    source, destination: Plug
}

struct MeshMaterialBindings
{
    fallback: u32 = NoMaterial
    faces:    Array!{u32}
}

impl MeshMaterialBindings
{
    mtd const material(face: u32)->u32
    {
        if face >= .faces.count or .faces[face] == NoMaterial
        {
            return .fallback
        }

        return .faces[face]
    }

    mtd const hasAssignment()->bool => .fallback != NoMaterial or not .faces.isEmpty()
}

// Maya stores material values on shader nodes and assignments on shading-engine connections.
struct MaterialGraph
{
    shaders:     Array!{Shader}
    names:       HashTable!{string, u32}
    connections: Array!{Connection}
}

impl MaterialGraph
{
    mtd addNode(kind: ShaderKind, name: string)->u32 fail
        where .names keeps name
        where .shaders keeps name
        where ends .names
        where ends .shaders
    {
        if name.count == 0
        {
            fail InvalidFormatError{"Maya shading node is missing its name"}
        }

        if .shaders.count >= Swag.U32.Max
        {
            fail limitError("Maya exceeds the limit of % shading nodes", Swag.U32.Max)
        }

        let id = cast(u32, .shaders.count)
        discard .names.add(name, id)
        .shaders.add(Shader.create(kind, name))
        return id
    }

    mtd const find(name: string)->u32
    {
        let shortName = name.count != 0 and name[0] == ':' ? name[1 until] : name
        return .names.getOrDefault(shortName, Missing)
    }

    mtd connect(source, destination: string)
        where .connections keeps destination
        where .connections keeps source
        where ends .connections
    {
        let input  = Plug.parse(source)
        let output = Plug.parse(destination)
        if input.node.count != 0 and output.node.count != 0
        {
            .connections.add({input, output})
        }
    }

    mtd const publish(document: *Document, scene: *Scene, options: ImportOptions, baseDirectory: maybe string, inputBytes: u64)->Array!{MeshMaterialBindings} fail
        where waits
    {
        var resolver = MaterialResolver{graph: me, degrees: document.degrees, images: {options: options, loadedBytes: inputBytes}}
        if baseDirectory
        {
            resolver.files.baseDirectory = baseDirectory
        }

        try resolver.publish(scene)

        var result: #returntype
        if resolver.indices.isEmpty()
        {
            return result
        }

        result.resize(document.nodes.count)
        for ref connection in .connections
        {
            let plug = meshObjectPlug(connection.source.attribute)
            if not plug.valid
            {
                continue
            }

            let group = .find(connection.destination.node)
            if group == Missing or .shaders[group].kind != .Group
            {
                continue
            }

            let assignment = resolver.input(group, ["ss", "surfaceShader"])
            let shader     = .find(assignment.node)
            if shader == Missing or resolver.indices[shader] == NoMaterial
            {
                continue
            }

            let path = connection.source.node
            var node = document.findPlacement(path)
            if node != Missing and plug.instance != Missing and Utf8.indexOf(path, '|') == Swag.U64.Max
            {
                node = document.dag.at(node, plug.instance)
            }

            if node == Missing
            {
                continue
            }

            let shape = document.nodes[node].shape
            if shape == Missing
            {
                continue
            }

            let material = resolver.indices[shader]
            if plug.group != Missing
            {
                let faces = document.geometry(shape)
                try assignFaces(ref document.shapes[shape], faces, ref result[node], objectGroupKey(plug), material)
            }
            else
            {
                result[node].fallback = material
            }
        }

        try .linkUvSets(document, scene, result, resolver.links)
        return result
    }

    // Sets the texture coordinates of the slots that a UV chooser drives. A material is shared by
    // its meshes, so one set serves them all.
    private mtd const linkUvSets(document: *Document, scene: *Scene, bindings: Array!{MeshMaterialBindings}, links: Array!{UvLink}) fail
    {
        for ref link in links
        {
            try checkImportCancellation("Maya")
            var sets: HashTable!{u32, u32}     // UV set picked for each mesh node.
            for ref connection in .connections
            {
                let input = connection.destination.attribute
                if connection.destination.node != link.chooser or
                   not (Utf8.startsWith(input, "uvs[") or Utf8.startsWith(input, "uvSets["))
                {
                    continue
                }

                let node  = document.findNode(connection.source.node)
                let index = uvSetIndex(connection.source.attribute)
                if node != Missing and index != Missing and document.nodes[node].shape != Missing
                {
                    discard sets.add(node, index)
                }
            }

            var picked = Missing
            var mixed  = false
            for ref binding, node in bindings
            {
                if binding.fallback != link.material and not binding.faces.contains(link.material)
                {
                    continue
                }

                let source = document.sourceNode(cast(u32, node))
                let shape  = document.geometry(document.nodes[source].shape)
                let file   = sets.getOrDefault(source, 0)

                // The meshes keep their sets in the order of the file, without the empty ones.
                var set = 0_u32
                if file != 0
                {
                    set = shape.uv.isEmpty() ? 0 : 1
                    var found = false
                    for ref more in shape.moreUv
                    {
                        if more.index == file
                        {
                            found = true
                            break
                        }

                        set += 1
                    }

                    if not found or set >= 4
                    {
                        scene.noteIgnored("Maya link to a UV set that the mesh does not keep")
                        set = 0
                    }
                }

                mixed  = mixed or (picked != Missing and picked != set)
                picked = picked == Missing ? set : Math.max(picked, set)
            }

            if mixed
            {
                scene.noteIgnored("Maya UV sets linked differently on the meshes of one material")
            }

            if picked != Missing
            {
                scene.materials[link.material].textures[cast(u32, link.slot)].texCoord = picked
            }
        }
    }
}

private func uvSetIndex(attribute: string)->u32
{
    let bracket = Utf8.indexOf(attribute, '[')
    let closing = Utf8.indexOf(attribute, ']')
    if bracket == Swag.U64.Max or closing == Swag.U64.Max or closing <= bracket
    {
        return Missing
    }

    let name = attribute[until bracket]
    if name != "uvst" and name != "uvSet"
    {
        return Missing
    }

    return catch cast(u32, StrConv.toS64(attribute[bracket + 1 until closing])) orelse Missing
}

private func assignFaces(shape, geometry: *const Shape, binding: *MeshMaterialBindings, group: u64, material: u32) fail
{
    if geometry.faceCount == 0 or shape.intermediate
    {
        return
    }

    let components = shape.groups.tryFind(group)
    if not components
    {
        return
    }

    if binding.faces.isEmpty()
    {
        if geometry.faces.count != geometry.faceCount
        {
            fail InvalidFormatError{"Maya mesh is missing polygon faces used by its material assignments"}
        }

        binding.faces.resize(geometry.faceCount)
        binding.faces.fill(NoMaterial)
    }

    for range in components.value
    {
        let end = range.last == Missing ? geometry.faceCount : range.last + 1
        if end > geometry.faceCount
        {
            fail invalidError("Maya face material assignment ends at face %, but the mesh has % faces",
                              range.last,
                              geometry.faceCount)
        }

        for index in range.first until end
        {
            binding.faces[index] = material
        }
    }
}
