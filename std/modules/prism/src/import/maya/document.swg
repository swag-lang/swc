#global namespace Maya

using Core, Core.Math, Core.Errors

const Missing = Swag.U32.Max
private const MaxHierarchyDepth = 256_u32

private struct DagNode
{
    name:      string = ""
    path:      String
    placement: Placement
    parent:    u32    = Missing
    shape:     u32    = Missing
    depth:     u32
    visible:   bool   = true
}

struct Document
{
    reader: Reader

    private
    {
        nodes:    Array!{DagNode}
        shapes:   Array!{Shape}
        paths:    HashTable!{String, u32}
        names:    HashTable!{string, Array!{u32}}
        selected: u32 = Missing
        meters:   f32 = 0.01
        degrees:  f32 = 1
        zUp:      bool
    }
}

impl Document
{
    mtd read() fail
    {
        try .reader.advance()
        while .reader.token.kind != .End
        {
            if .reader.token.kind == .Semicolon
            {
                try .reader.advance()
                continue
            }

            let command = try .reader.take()
            switch command
            {
            case "createNode":  try .readNode()
            case "setAttr":     try .readAttribute()
            case "select":      try .readSelection()
            case "currentUnit": try .readUnits()
            case "upAxis":      try .readUpAxis()
            default:            try .reader.skipArguments()
            }

            try .reader.finishCommand()
        }
    }

    private mtd readNode() fail
    {
        let kind     = try .reader.take()
        let previous = .selected
        .selected = Missing
        if kind != "transform" and kind != "mesh"
        {
            try .reader.skipArguments()
            return
        }

        var name, parentName: string = ""
        var skipSelect = false
        while .reader.token.isArgument()
        {
            let argument = try .reader.take()
            switch argument
            {
            case "-n", "-name":        name = try .reader.take()
            case "-p", "-parent":      parentName = try .reader.take()
            case "-ss", "-skipSelect": skipSelect = true
            default: break
            }
        }

        if name.count == 0
        {
            fail InvalidFormatError{"Maya ASCII transform or mesh is missing a node name"}
        }

        if .nodes.count >= Swag.U32.Max
        {
            fail limitError("Maya ASCII document exceeds the limit of % source nodes", Swag.U32.Max)
        }

        let index = cast(u32, .nodes.count)
        var node  = DagNode{name: name}
        if parentName.count != 0
        {
            node.parent = .findNode(parentName)
            if node.parent == Missing
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("Maya ASCII cannot resolve parent '%' of node '%'", parentName, name))}
            }

            node.depth = .nodes[node.parent].depth + 1
            if node.depth > MaxHierarchyDepth
            {
                fail limitError("Maya ASCII hierarchy exceeds the depth limit of %", MaxHierarchyDepth)
            }

            node.path = .nodes[node.parent].path
        }

        node.path += "|"
        node.path += name
        if .paths.contains(node.path)
        {
            fail invalidError("Maya ASCII already has node '%'", node.path)
        }

        if kind == "mesh"
        {
            node.shape = cast(u32, .shapes.count)
            .shapes.add({})
        }

        discard .paths.add(node.path, index)
        .names.findOrAdd(name).value.add(index)
        .nodes.add(#move node)
        .selected = skipSelect ? previous : index
    }

    private mtd const findNode(name: string)->u32
    {
        if name.count == 0
        {
            return Missing
        }

        if name[0] == '|'
        {
            return .paths.getOrDefault(name, Missing)
        }

        let split      = Utf8.lastIndexOf(name, '|')
        let leaf       = split == Swag.U64.Max ? name : name[split + 1 until]
        let candidates = .names.tryFind(leaf)
        if not candidates
        {
            return Missing
        }

        let nodes = ref candidates.value
        if split == Swag.U64.Max
        {
            return nodes.count == 1 ? nodes[0] : Missing
        }

        var found = Missing
        for index in nodes
        {
            let path = .nodes[index].path.toString()
            if path.count > name.count and
               path[path.count - name.count - 1] == '|' and
               path[path.count - name.count until ] == name
            {
                if found != Missing
                {
                    return Missing
                }

                found = index
            }
        }

        return found
    }

    private mtd readSelection() fail
    {
        .selected = Missing
        while .reader.token.isArgument()
        {
            let isFlag = .reader.token.isFlag()
            let name   = try .reader.take()
            if not isFlag
            {
                .selected = .findNode(name)
            }
        }
    }

    private mtd readAttribute() fail
    {
        var name: string = ""
        while .reader.token.isArgument()
        {
            if not .reader.token.isFlag()
            {
                if name.count != 0
                {
                    break
                }

                name = try .reader.take()
                continue
            }

            let flag = try .reader.take()
            switch flag
            {
            case "-s", "-size", "-ch", "-capacityHint", "-type", "-typ",
                 "-k", "-keyable", "-l", "-lock", "-cb", "-channelBox":
                discard try .reader.take()

            default: break
            }
        }

        if not .reader.token.isArgument()
        {
            return
        }

        var index = .selected
        let dot   = Utf8.indexOf(name, '.')
        if dot != Swag.U64.Max and dot > 0
        {
            index = .findNode(name[until dot])
            name  = name[dot until]
        }

        if index == Missing
        {
            try .reader.skipArguments()
            return
        }

        let node = ref .nodes[index]
        if name == ".v" or name == ".visibility"
        {
            node.visible = try .reader.boolean()
        }
        else if node.shape != Missing
        {
            try .shapes[node.shape].read(name, ref .reader)
        }
        else
        {
            try node.placement.read(name, ref .reader)
        }
    }

    private mtd readUnits() fail
    {
        while .reader.token.isArgument()
        {
            let argument = try .reader.take()
            switch argument
            {
            case "-l", "-linear":
                let unit = try .reader.take()
                switch unit
                {
                case "mm", "millimeter": .meters = 0.001
                case "cm", "centimeter": .meters = 0.01
                case "m", "meter":       .meters = 1
                case "km", "kilometer":  .meters = 1000
                case "in", "inch":       .meters = 0.0254
                case "ft", "foot":       .meters = 0.3048
                case "yd", "yard":       .meters = 0.9144
                case "mi", "mile":       .meters = 1609.344
                default: fail invalidError("Maya ASCII does not recognize linear unit '%'", unit)
                }

            case "-a", "-angle":
                let unit = try .reader.take()
                switch unit
                {
                case "deg", "degree": .degrees = 1
                case "rad", "radian": .degrees = Math.toDegrees(1_f32)
                default: fail invalidError("Maya ASCII does not recognize angle unit '%'", unit)
                }

            default:
                break
            }
        }
    }

    private mtd readUpAxis() fail
    {
        while .reader.token.isArgument()
        {
            let argument = try .reader.take()
            if argument == "-ax" or argument == "-axis"
            {
                let axis = try .reader.take()
                if axis != "y" and axis != "z"
                {
                    fail invalidError("Maya ASCII up axis accepts 'y' or 'z', found '%'", axis)
                }

                .zUp = axis == "z"
            }
        }
    }

    mtd const build(options: ImportOptions)->Scene fail
    {
        var included: Array!{bool}
        included.resize(.nodes.count)
        for index in reversed(.nodes.count)
        {
            let node = ref .nodes[index]
            if node.shape != Missing
            {
                let shape = ref .shapes[node.shape]
                included[index] = not shape.intermediate and shape.faceCount > 0
            }

            if included[index] and node.parent != Missing
            {
                included[node.parent] = true
            }
        }

        var scene:  Scene
        var output: Array!{u32}
        output.resize(.nodes.count)
        output.fill(Missing)
        var builder = MeshBuilder{options: options, meters: .meters}
        let up      = Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2).toMatrix4x4()
        for ref node, index in .nodes where included[index]
        {
            try checkImportCancellation("Maya ASCII")
            if scene.nodes.count >= Math.min(options.maxNodes, Swag.U32.Max)
            {
                fail limitError("Maya ASCII scene exceeds the limit of % nodes", options.maxNodes)
            }

            let outputIndex = cast(u32, scene.nodes.count)
            output[index] = outputIndex
            let parent = node.parent == Missing or not node.placement.inherits ? Missing : output[node.parent]
            var result = Node{name: node.name, visible: node.visible, hasMatrix: true}
            result.matrix = try node.placement.matrix(.meters, .degrees)
            if parent == Missing
            {
                if .zUp
                {
                    result.matrix = result.matrix.multiplied(up)
                }

                // A node that ignores its parent's transform still inherits its visibility.
                var ancestor = node.parent
                while ancestor != Missing and result.visible
                {
                    result.visible = .nodes[ancestor].visible
                    ancestor       = .nodes[ancestor].parent
                }

                scene.roots.add(outputIndex)
            }
            else
            {
                scene.nodes[parent].children.add(outputIndex)
            }

            if node.shape != Missing
            {
                var primitive = try builder.build(ref .shapes[node.shape], node.name)
                if not primitive.indices.isEmpty()
                {
                    var mesh = Mesh{name: node.name}
                    mesh.primitives.add(#move primitive)
                    result.mesh = cast(u32, scene.meshes.count)
                    scene.meshes.add(#move mesh)
                }
            }

            scene.nodes.add(#move result)
        }

        if scene.meshes.isEmpty()
        {
            fail UnsupportedFormatError{"Maya ASCII scene has no baked polygon mesh with an area"}
        }

        return scene
    }
}
