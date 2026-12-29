#global namespace Maya

using Core, Core.Math, Core.Errors

func isBinary(bytes: [..] const u8)->bool
    => (bytes.count >= 12 and Utf8.startsWith(bytes, "FOR4") and Utf8.startsWith(bytes[8 until], "Maya")) or
       (bytes.count >= 20 and Utf8.startsWith(bytes, "FOR8") and Utf8.startsWith(bytes[16 until], "Maya"))

func readBinary(bytes: [..] const u8, document: *Document) fail
{
    let wide  = Utf8.startsWith(bytes, "FOR8")
    var input = BinaryCursor{bytes: bytes}
    let root  = try input.chunk(wide)
    if root.form != "Maya" or input.remaining() != 0
    {
        fail InvalidFormatError{"Maya Binary needs a top-level Maya container covering the file"}
    }

    // Binary Maya writes the internal units even when the file declares different display units.
    document.degrees = Math.toDegrees(1_f32)
    document.animationStore.secondsPerUnit = 1.0 / MayaTicksPerSecond
    var children = BinaryCursor{bytes: root.content}
    while children.remaining() != 0
    {
        try checkImportCancellation("Maya Binary")
        let child = try children.chunk(wide)
        let kind  = child.form
        // The records of binary file references are not decoded.
        if child.tag == "FREF" or
           child.tag == "FRDI" or
           kind == "RFRN" or
           (kind == "HEAD" and hasReferenceRecord(child.content, wide))
        {
            document.references.note(String.from("Maya Binary file references"))
        }
        else if kind == "CONS"
        {
            try readConnections(child.content, wide, ref document.materialGraph)
        }
        else if kind == "XFRM" or
                kind == "JOIN" or
                kind == "DMSH" or
                kind == "SLCT" or
                viewKind(kind) != .None or
                shaderKind(kind) != .None or
                generatorKind(kind) != .None or
                animationKind(kind) != .None or
                skinKind(kind) != .None
        {
            try readNode(child, wide, document)
        }
    }
}

// The header records are otherwise not read, so a damaged one ends the search without an error.
private func hasReferenceRecord(bytes: [..] const u8, wide: bool)->bool
{
    var list = BinaryCursor{bytes: bytes}
    while list.remaining() != 0
    {
        let item = catch list.chunk(wide) { return false }
        if item.tag == "FREF" or item.tag == "FRDI"
        {
            return true
        }
    }

    return false
}

private func readConnections(bytes: [..] const u8, wide: bool, graph: *MaterialGraph) fail
{
    var list = BinaryCursor{bytes: bytes}
    while list.remaining() != 0
    {
        try checkImportCancellation("Maya Binary")
        let child = try list.chunk(wide)
        if child.form == "CONN"
        {
            var form = BinaryCursor{bytes: child.content}
            while form.remaining() != 0
            {
                let item = try form.chunk(wide)
                if item.tag == "CWFL"
                {
                    var value = BinaryCursor{bytes: item.content}
                    try value.skip(1)
                    let source = try value.cString()
                    let tail   = item.content[value.offset until]
                    let end    = Math.min(Slice.findLinear(tail, 0_u8), tail.count)
                    graph.connect(source, cast(string, tail[until end]))
                }
            }
        }
    }
}

private func readNode(form: BinaryChunk, wide: bool, document: *Document) fail
{
    var node, shader, generator, curve, skin = Missing
    let view                                 = viewKind(form.form)
    let shaderType                           = shaderKind(form.form)
    let generatorType                        = generatorKind(form.form)
    let curveType                            = animationKind(form.form)
    let skinType                             = skinKind(form.form)
    var childChunks                          = BinaryCursor{bytes: form.content}
    var outMesh, cachedMesh: [..] const u8   = []
    while childChunks.remaining() != 0
    {
        let chunk = try childChunks.chunk(wide)
        if form.form == "SLCT" and chunk.tag == "SLCT"
        {
            let end  = Slice.findLinear(chunk.content, 0_u8)
            let name = cast(string, chunk.content[until Math.min(end, chunk.content.count)])
            node      = document.findNode(name.count != 0 and name[0] == ':' ? name[1 until] : name)
            shader    = document.materialGraph.find(name)
            generator = document.generators.find(name)
            curve     = document.animationStore.find(name)
            skin      = document.skinStore.find(name)
            continue
        }

        if form.form != "SLCT" and chunk.tag == "CREA"
        {
            if node != Missing or
               shader != Missing or
               generator != Missing or
               curve != Missing or
               skin != Missing
            {
                fail InvalidFormatError{"Maya Binary node already has a creation record"}
            }

            let creation = try nodeNames(chunk.content)
            if shaderType != .None
            {
                shader = try document.materialGraph.addNode(shaderType, creation.name)
            }
            else if generatorType != .None
            {
                generator = try document.generators.addNode(generatorType, creation.name)
            }
            else if curveType != .None
            {
                curve = try document.animationStore.add(curveType, creation.name)
            }
            else if skinType != .None
            {
                skin = try document.skinStore.add(skinType, creation.name)
            }
            else if view != .None
            {
                node = try document.addViewNode(view, creation.name, creation.parent)
            }
            else
            {
                node = try document.addNode(creation.name, creation.parent, isMesh: form.form == "DMSH")
            }

            continue
        }

        if chunk.form.count != 0
        {
            continue
        }

        if shader != Missing
        {
            if isNumericAttribute(chunk.tag) or chunk.tag == "STR "
            {
                var value = BinaryCursor{bytes: chunk.content}
                let name  = try value.cString()
                try value.skip(1)
                var data = BinaryAttribute{cursor: value, single: isSingle(chunk.tag)}
                try document.materialGraph.shaders[shader].read(name, ref data)
            }

            continue
        }

        if generator != Missing
        {
            if isNumericAttribute(chunk.tag)
            {
                var value = BinaryCursor{bytes: chunk.content}
                let name  = try value.cString()
                try value.skip(1)
                var data = BinaryAttribute{cursor: value, single: isSingle(chunk.tag)}
                try document.generators.items[generator].read(name, ref data)
            }

            continue
        }

        if curve != Missing
        {
            try document.animationStore.readBinary(curve, chunk)
            continue
        }

        if skin != Missing
        {
            try document.skinStore.readBinary(skin, chunk)
            continue
        }

        if node == Missing
        {
            continue
        }

        switch chunk.tag
        {
        case "MESH":
            if document.nodes[node].shape != Missing
            {
                var value = BinaryCursor{bytes: chunk.content}
                let name  = try value.cString()
                try value.skip(1)
                if name == "o" or name == "outMesh"
                {
                    outMesh = chunk.content[value.offset until]
                }
                else if name == "ci" or name == "cachedInMesh"
                {
                    cachedMesh = chunk.content[value.offset until]
                }
            }

        case "CMP#":
            let shape = document.nodes[node].shape
            if shape != Missing
            {
                var value    = BinaryCursor{bytes: chunk.content}
                let property = try value.cString()
                let plug     = meshObjectPlug(property)
                if plug.valid and plug.group != Missing and isGroupComponents(property)
                {
                    try value.skip(1)
                    discard document.shapes[shape].groups.add(objectGroupKey(plug), try readBinaryComponents(ref value))
                }
            }

        case "MATR":
            // Only transforms have a matrix attribute to read, their offset parent matrix.
            if document.nodes[node].shape == Missing and document.nodes[node].view == Missing
            {
                try readAttribute(chunk, node, document)
            }

        default:
            if isNumericAttribute(chunk.tag)
            {
                try readAttribute(chunk, node, document)
            }
        }
    }

    if node == Missing
    {
        if shader == Missing and
           generator == Missing and
           curve == Missing and
           skin == Missing and
           form.form != "SLCT"
        {
            fail InvalidFormatError{"Maya Binary node is missing its creation record"}
        }

        return
    }

    let shapeIndex = document.nodes[node].shape
    if shapeIndex != Missing and (outMesh.count != 0 or cachedMesh.count != 0)
    {
        let shape = ref document.shapes[shapeIndex]
        if not shape.intermediate
        {
            shape.positions.clear()
            shape.edges.clear()
            shape.faces.clear()
            shape.uv.clear()
            shape.moreUv.clear()
            shape.lockedBinary = false
            shape.faceCount = 0
            try readBinaryMesh(outMesh.count != 0 ? outMesh : cachedMesh, shape)
        }
        else
        {
            shape.binaryMesh = outMesh.count != 0 ? outMesh : cachedMesh
        }
    }
}

private func nodeNames(bytes: [..] const u8)->struct {name: string, parent: string} fail
{
    var cursor = BinaryCursor{bytes: bytes}
    let flags  = try cursor.read!{u8}()
    if flags & 0x80
    {
        const UuidBytes = 16
        if cursor.remaining() < UuidBytes
        {
            fail InvalidFormatError{"Maya Binary node creation record is missing its UUID"}
        }

        cursor.bytes = bytes[until bytes.count - UuidBytes]
    }

    let name   = try cursor.cString()
    let parent = cursor.remaining() == 0 ? "" : try cursor.cString()
    return {name, parent}
}

private func isNumericAttribute(tag: string)->bool
    => tag == "DBLE" or
       tag == "DBL2" or
       tag == "DBL3" or
       tag == "DBL4" or
       tag == "FLT2" or
       tag == "FLT3" or
       tag == "FLT4" or
       tag == "CMPD" or
       tag == "CMPF"

private func isSingle(tag: string)->bool => tag[0] == 'F' or tag == "CMPF"

private func readAttribute(chunk: BinaryChunk, node: u32, document: *Document) fail
{
    var cursor = BinaryCursor{bytes: chunk.content}
    let name   = try cursor.cString()
    try cursor.skip(1)
    var data  = BinaryAttribute{cursor: cursor, single: isSingle(chunk.tag)}
    let entry = ref document.nodes[node]
    if name == "v" or name == "visibility"
    {
        entry.visible = try data.boolean()
    }
    else if entry.view != Missing
    {
        try document.views[entry.view].read(name, ref data)
    }
    else if entry.shape == Missing
    {
        try entry.placement.read(name, ref data)
    }
    else if name == "io" or name == "intermediateObject"
    {
        document.shapes[entry.shape].intermediate = try data.boolean()
    }
    else if Utf8.startsWith(name, "pt[") or Utf8.startsWith(name, "pnts[")
    {
        let bracket = Utf8.indexOf(name, '[')
        let range   = try IndexRange.parse(name[bracket + 1 until])
        for index in range.first until range.last + 1
        {
            if index % 16384 == 0
            {
                try checkImportCancellation("Maya Binary")
            }

            discard document.shapes[entry.shape].offsets.add(index, try data.vector3())
        }
    }
    else
    {
        return
    }

    if data.cursor.remaining() != 0
    {
        fail invalidError("Maya Binary attribute '%' has extra data after its value", name)
    }
}
