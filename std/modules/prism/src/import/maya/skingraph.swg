#global namespace Maya

using Core, Core.Math

private const MaxSkinHistoryDepth = 256_u32

struct SkinPath
{
    cluster:   u32 = Missing
    source:    u32 = Missing
    hasTweaks: bool
}

// Keeps only the geometry input and matrix links used by skin clusters and their history.
struct SkinGraph
{
    meshInputs:   HashTable!{u32, Plug}
    filterInputs: HashTable!{u64, Plug}
    joints:       HashTable!{u32, HashTable!{u32, u32}}     // Cluster, logical matrix slot, DAG node.
}

impl SkinGraph
{
    func read(document: *const Document)->SkinGraph fail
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
            }
            else if node != Missing and attribute.index != Missing
            {
                let kind = document.skinStore.items[node].kind
                if geometryInput(attribute)
                {
                    discard result.filterInputs.add(Math.make64(node, attribute.index), connection.source)
                }
                else if kind == .Cluster and (attribute.name == "ma" or attribute.name == "matrix")
                {
                    let source = indexedAttribute(connection.source.attribute)
                    if source.index == 0 and (source.name == "wm" or source.name == "worldMatrix")
                    {
                        let joint = dagNode(document, connection.source.node)
                        discard result.joints.findOrAdd(node).value.add(attribute.index, joint)
                    }
                }
            }
        }

        return result
    }

    mtd const skinPath(document: *const Document, mesh: u32)->SkinPath
    {
        var result: #returntype
        var output = .meshInputs.getOrDefault(mesh, {})
        for _ in MaxSkinHistoryDepth
        {
            if not output.node.count
            {
                return result
            }

            let attribute = indexedAttribute(output.attribute)
            if attribute.index == Missing or attribute.tail.count
            {
                return result
            }

            if attribute.index == 0 and meshOutput(attribute.name)
            {
                let original = dagNode(document, output.node)
                if original != Missing and document.nodes[original].shape != Missing
                {
                    result.source = original
                }

                return result
            }

            let node = document.skinStore.find(output.node)
            if node == Missing or (attribute.name != "og" and attribute.name != "outputGeometry")
            {
                return result
            }

            let source = ref document.skinStore.items[node]
            if source.kind == .Cluster
            {
                // A stack of skin clusters needs more than one deformation on the same shape.
                if result.cluster != Missing
                {
                    return result
                }

                result.cluster = node
            }
            else if source.kind == .Tweak
            {
                result.hasTweaks = result.hasTweaks or source.hasTweaks
            }

            output = .filterInputs.getOrDefault(Math.make64(node, attribute.index), {})
        }

        return result
    }
}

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

private func dagNode(document: *const Document, name: string)->u32
    => document.findNode(name.count and name[0] == ':' ? name[1 until] : name)
