#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math

private const MaxSkinHistoryDepth = 256_u32

// The deformer history between a visible mesh and the undeformed geometry it draws.
struct SkinPath
{
    cluster:     u32 = Missing
    source:      u32 = Missing
    hasTweaks:   bool
    stacked:     bool                   // More than one skin cluster.
    blends:      Array!{BlendStage}     // From the output toward the source.
    unsupported: Array!{string}         // Deformers the import does not apply.
}

// Keeps only the geometry inputs, matrix links and blend shape links of the deformer history.
struct SkinGraph
{
    meshInputs:   HashTable!{u32, Plug}
    filterInputs: HashTable!{string, HashTable!{u32, Plug}}
    joints:       HashTable!{u32, HashTable!{u32, u32}}     // Cluster, logical matrix slot, DAG node.
    blendLinks:   Array!{BlendLink}
}

impl SkinGraph
{
    func read(document: *Document)->SkinGraph fail
    {
        var result: #returntype
        for connection, index in document.materialGraph.connections
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya")
            }

            let destination = connection.destination
            let node        = document.skinStore.find(destination.node)
            let attribute   = indexedAttribute(destination.attribute)
            if attribute.name == "i" or attribute.name == "inMesh"
            {
                let mesh = dagNode(document, destination.node)
                if mesh != Missing and document.nodes[mesh].shape != Missing
                {
                    discard result.meshInputs.add(mesh, connection.source)
                }

                continue
            }

            if attribute.index != Missing and geometryInput(attribute)
            {
                discard result.filterInputs.findOrAdd(plainName(destination.node)).value.add(attribute.index, connection.source)
                continue
            }

            if node == Missing
            {
                continue
            }

            let kind = document.skinStore.items[node].kind
            if kind == .Blend
            {
                addBlendLink(ref result.blendLinks, node, destination.attribute, connection.source)
            }
            else if kind == .Cluster and attribute.index != Missing and (attribute.name == "ma" or attribute.name == "matrix")
            {
                let source = indexedAttribute(connection.source.attribute)
                if source.index == 0 and (source.name == "wm" or source.name == "worldMatrix")
                {
                    let joint = dagNode(document, connection.source.node)
                    discard result.joints.findOrAdd(node).value.add(attribute.index, joint)
                }
            }
        }

        return result
    }

    mtd const skinPath(document: *Document, mesh: u32)->SkinPath
    {
        var result: #returntype
        var output = .meshInputs.getOrDefault(mesh, {})
        for _ in MaxSkinHistoryDepth
        {
            if not output.node.count
            {
                break
            }

            let attribute = indexedAttribute(output.attribute)
            if attribute.index == Missing or attribute.tail.count
            {
                break
            }

            if attribute.index == 0 and meshOutput(attribute.name)
            {
                let original = dagNode(document, output.node)
                if original != Missing and document.nodes[original].shape != Missing
                {
                    result.source = original
                }

                break
            }

            if attribute.name != "og" and attribute.name != "outputGeometry"
            {
                break
            }

            let node = document.skinStore.find(output.node)
            if node == Missing
            {
                result.unsupported.add(plainName(output.node))
            }
            else
            {
                let source = ref document.skinStore.items[node]
                switch source.kind
                {
                case .Cluster:
                    result.stacked = result.stacked or result.cluster != Missing
                    result.cluster = node

                case .Blend:
                    result.blends.add({node: node, geometry: attribute.index, downstream: result.cluster == Missing})

                case .Tweak:
                    result.hasTweaks = result.hasTweaks or source.hasTweaks

                default:
                    break
                }
            }

            let inputs = .filterInputs.tryFind(plainName(output.node))
            output = inputs ? inputs.value.getOrDefault(attribute.index, {}) : Plug{}
        }

        // Without a skin cluster, no blend shape follows one.
        if result.cluster == Missing
        {
            for ref stage in result.blends
            {
                stage.downstream = false
            }
        }

        return result
    }
}

// A live target mesh or a driven weight of blend shape `node`.
private func addBlendLink(links: *Array!{BlendLink}, node: u32, attribute: string, source: Plug)
{
    let last = Utf8.lastIndexOf(attribute, '.')
    if last == Swag.U64.Max
    {
        let weight = indexedAttribute(attribute)
        if (weight.name != "w" and weight.name != "weight") or weight.index == Missing
        {
            return
        }

        links.add({node: node, group: weight.index, item: Missing, source: source})
        return
    }

    let name = attribute[last + 1 until]
    if name != "igt" and name != "inputGeomTarget"
    {
        return
    }

    var indices: [3] u32
    var rest = attribute[until last]
    for level in 3
    {
        let part = indexedAttribute(rest)
        if part.index == Missing
        {
            return
        }

        indices[level] = part.index
        rest           = part.tail.count ? part.tail[1 until] : ""
    }

    links.add({node, indices[0], indices[1], indices[2], source})
}

private func plainName(name: string)->string
    => name.count and name[0] == ':' ? name[1 until] : name

private struct IndexedAttribute
{
    name, tail: string = ""
    index:      u32
}

private func indexedAttribute(text: string)->IndexedAttribute
{
    let start = Utf8.indexOf(text, '[')
    if start == Swag.U64.Max
    {
        return {name: text}
    }

    let rest = text[start + 1 until]
    let end  = Utf8.indexOf(rest, ']')
    if end == Swag.U64.Max
    {
        return {index: Missing}
    }

    let index = catch StrConv.toU32(rest[until end]) orelse Missing
    return {text[until start], rest[end + 1 until], index}
}

private func geometryInput(attribute: IndexedAttribute)->bool
    => ((attribute.name == "ip" or attribute.name == "input") and
        (attribute.tail == ".ig" or attribute.tail == ".inputGeometry")) or
       ((attribute.name == "ig" or attribute.name == "inputGeometry") and not attribute.tail.count)

private func meshOutput(name: string)->bool
    => name == "o" or name == "outMesh" or name == "w" or name == "worldMesh"

private func dagNode(document: *Document, name: string)->u32
    => document.findNode(name.count and name[0] == ':' ? name[1 until] : name)
