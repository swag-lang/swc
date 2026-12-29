#global namespace Maya

using Core, Core.Math, Core.Errors

const Missing = Swag.U32.Max
const MaxHierarchyDepth = 256_u32

struct DagNode
{
    name:            string = ""
    placement:       Placement
    parent:          u32    = Missing
    shape:           u32    = Missing
    view:            u32    = Missing
    prototype:       u32    = Missing
    depth:           u32
    visible:         bool   = true
    inheritMaterial: bool
}

struct Document
{
    reader:         Reader
    nodes:          Array!{DagNode}
    shapes:         Array!{Shape}
    views:          Array!{ViewNode}
    materialGraph:  MaterialGraph
    generators:     GeneratorStore
    animationStore: AnimationStore
    skinStore:      SkinStore
    dag:            DagInstances
    references:     References
    meters:         f32 = 0.01
    degrees:        f32 = 1

    private
    {
        children:          HashTable!{u32, HashTable!{string, u32}}     // Nodes by parent, then name.
        names:             HashTable!{string, Array!{u32}}
        paths:             PathIndex     // Built by the partial paths read.
        selected:          u32    = Missing
        selectedShader:    u32    = Missing
        selectedGenerator: u32    = Missing
        selectedCurve:     u32    = Missing
        selectedSkin:      u32    = Missing
        zUp:               bool
        unresolvedScale:   bool
        drivenOffset:      bool
        rationalNurbs:     bool
        trimmedNurbs:      bool
        evaluated:         string = ""     // Evaluation the import does not run.
    }
}

private struct MeshVariant
{
    shape, binding, mesh: u32
    skin:  maybe *const SkinBinding
    morph: maybe *const MorphBinding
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
            if command == "createNode" or
               command == "select" or
               command == "setAttr" or
               command == "connectAttr" or
               command == "parent"
            {
                try .loadReferences()
            }

            switch command
            {
            case "file":        try .readFileCommand()
            case "createNode":  try .readNode()
            case "setAttr":     try .readAttribute()
            case "select":      try .readSelection()
            case "connectAttr": try .readConnection()
            case "parent":      try .readParents()
            case "currentUnit": try .readUnits()
            case "upAxis":      try .readUpAxis()
            default:            try .reader.skipArguments()
            }

            try .reader.finishCommand()
        }

        try .loadReferences()
    }

    // Reads the units and up axis of a file without its content, and reports whether it holds
    // animation curves.
    mtd readSettings()->bool fail
    {
        var animated = false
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
            case "currentUnit":
                try .readUnits()

            case "upAxis":
                try .readUpAxis()

            case "createNode":
                if .reader.token.isArgument() and animationKind(.reader.token.text) != .None
                {
                    animated = true
                }

                try .reader.skipArguments()

            default:
                try .reader.skipArguments()
            }

            try .reader.finishCommand()
        }

        return animated
    }

    private mtd readNode() fail
    {
        let kind              = try .reader.take()
        let view              = viewKind(kind)
        let shader            = shaderKind(kind)
        let generator         = generatorKind(kind)
        let curve             = animationKind(kind)
        let skin              = skinKind(kind)
        let previous          = .selected
        let previousShader    = .selectedShader
        let previousGenerator = .selectedGenerator
        let previousCurve     = .selectedCurve
        let previousSkin      = .selectedSkin
        .selected          = Missing
        .selectedShader    = Missing
        .selectedGenerator = Missing
        .selectedCurve     = Missing
        .selectedSkin      = Missing
        .references.selected = ""
        if kind == "reference"
        {
            while .reader.token.isArgument()
            {
                let argument = try .reader.take()
                if argument == "-n" or argument == "-name"
                {
                    .references.selected = .references.qualify(try .reader.take())
                    .references.addNode(.references.selected)
                }
            }

            return
        }

        if kind == "ikHandle"
        {
            .evaluated = "Maya IK handles need baking"
        }
        else if kind == "timeEditorClip" or kind == "animClip" or kind == "timeWarp"
        {
            .evaluated = "Maya animation editor clips and time warps need baking"
        }

        let nurbs = kind == "nurbsCurve" ? NurbsKind.Curve :
                    kind == "nurbsSurface" ? NurbsKind.Surface : NurbsKind.None
        if kind != "transform" and
           kind != "joint" and
           kind != "mesh" and
           nurbs == .None and
           view == .None and
           shader == .None and
           generator == .None and
           curve == .None and
           skin == .None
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
            case "-n", "-name":        name = .references.qualify(try .reader.take())
            case "-p", "-parent":      parentName = .references.qualify(try .reader.take())
            case "-ss", "-skipSelect": skipSelect = true
            default: break
            }
        }

        if shader != .None
        {
            .selectedShader = try .materialGraph.addNode(shader, name)
        }
        else if generator != .None
        {
            .selectedGenerator = try .generators.addNode(generator, name)
        }
        else if curve != .None
        {
            .selectedCurve = try .animationStore.add(curve, name)
        }
        else if skin != .None
        {
            .selectedSkin = try .skinStore.add(skin, name)
        }
        else
        {
            .selected = view == .None ? try .addNode(name, parentName, isMesh: kind == "mesh" or nurbs != .None)
                        : try .addViewNode(view, name, parentName)
            if nurbs != .None
            {
                .shapes[.nodes[.selected].shape].nurbs.kind = nurbs
            }
        }

        if skipSelect
        {
            .selected          = previous
            .selectedShader    = previousShader
            .selectedGenerator = previousGenerator
            .selectedCurve     = previousCurve
            .selectedSkin      = previousSkin
        }
    }

    mtd addViewNode(kind: ViewKind, name, parentName: string)->u32 fail
    {
        let index = try .addNode(name, parentName, false)
        .nodes[index].view = cast(u32, .views.count)
        .views.add({kind: kind})
        return index
    }

    mtd addNode(name, parentName: string, isMesh: bool)->u32 fail
    {
        if name.count == 0
        {
            fail InvalidFormatError{"Maya transform or mesh is missing a node name"}
        }

        if .nodes.count >= Swag.U32.Max
        {
            fail limitError("Maya document exceeds the limit of % source nodes", Swag.U32.Max)
        }

        let index = cast(u32, .nodes.count)
        var node  = DagNode{name: name}
        if parentName.count != 0
        {
            node.parent = .findNode(parentName)
            if node.parent == Missing and .references.isUnread(parentName)
            {
                .references.note(Format.toString("Maya node % parented under an unread reference", name))
            }
            else if node.parent == Missing
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("Maya cannot resolve parent '%' of node '%'", parentName, name))}
            }

            if node.parent != Missing
            {
                node.depth = .nodes[node.parent].depth + 1
                if node.depth > MaxHierarchyDepth
                {
                    fail limitError("Maya hierarchy exceeds the depth limit of %", MaxHierarchyDepth)
                }
            }
        }

        try .addChild(node.parent, name, index)

        if isMesh
        {
            node.shape = cast(u32, .shapes.count)
            .shapes.add({})
        }

        .names.findOrAdd(name).value.add(index)
        .nodes.add(#move node)
        .paths.add(.nodes.toSlice(), index)
        return index
    }

    // A full path names one node, so two children of a parent cannot share a name. Nodes keep no
    // path of their own: a long ancestor name would be stored once per descendant.
    private mtd addChild(parent: u32, name: string, index: u32) fail
    {
        if .childNamed(parent, name) != Missing
        {
            var path = String.from(name)
            var up   = parent
            while up != Missing
            {
                path = Format.toString("%|%", .nodes[up].name, path)
                up   = .nodes[up].parent
            }

            fail invalidError("Maya already has node '|%'", path)
        }

        discard .children.findOrAdd(parent).value.add(name, index)
    }

    private mtd const childNamed(parent: u32, name: string)->u32
    {
        let children = .children.tryFind(parent)
        return children ? children.value.getOrDefault(name, Missing) : Missing
    }

    // Follows the names of an absolute path, without its leading separator, from the world.
    private mtd const findPath(path: string)->u32
    {
        var parent = Missing
        var offset = 0_u64
        for _ in MaxHierarchyDepth + 1
        {
            let remainder = path[offset until]
            let split     = Utf8.indexOf(remainder, '|')
            let node      = .childNamed(parent, remainder[until Math.min(split, remainder.count)])
            if node == Missing or split == Swag.U64.Max
            {
                return node
            }

            offset += split + 1
            parent = node
        }

        return Missing
    }

    // Maya adds four navigation cameras to a new scene, each a shape under its world transform.
    private mtd const isStartupCamera(node: u32)->bool
    {
        let parent = .nodes[node].parent
        if parent == Missing or .nodes[parent].parent != Missing
        {
            return false
        }

        let name = .nodes[node].name
        switch .nodes[parent].name
        {
        case "persp": return name == "perspShape"
        case "top":   return name == "topShape"
        case "front": return name == "frontShape"
        case "side":  return name == "sideShape"
        default:      return false
        }
    }

    // The shape holding the topology that `shape` draws. Material groups stay with `shape`.
    mtd const geometry(shape: u32)->*const Shape
        where result from .shapes
    {
        let source = .shapes[shape].source
        return ref .shapes[source != Missing ? source : shape]
    }

    mtd findNode(name: string)->u32
        => .sourceNode(.findPlacement(name))

    mtd const sourceNode(node: u32)->u32
        => node != Missing and .nodes[node].prototype != Missing ? .nodes[node].prototype : node

    // A name is the name of one node, a full path from the world, or the end of a path.
    mtd findPlacement(name: string)->u32
    {
        if name.count == 0
        {
            return Missing
        }

        if name[0] == '|'
        {
            let existing = .findPath(name[1 until])
            return existing != Missing or .dag.links.isEmpty() ? existing : .resolveAdditionalPath(name[1 until])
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

        // The end of a path also matches the additional DAG paths of the nodes.
        if not .paths.contains(leaf)
        {
            for index in nodes
            {
                .paths.addLeaf(leaf, index)
                if let aliases = .dag.aliases.tryFind(index)
                {
                    for copy in aliases.value
                    {
                        .paths.addLeaf(leaf, copy)
                    }
                }
            }
        }

        return .paths.find(.nodes.toSlice(), name)
    }

    private mtd const resolveAdditionalPath(path: string)->u32
    {
        var parent = Missing
        var offset = 0_u64
        for _ in MaxHierarchyDepth + 1
        {
            let remainder = path[offset until]
            let split     = Utf8.indexOf(remainder, '|')
            let name      = remainder[until Math.min(split, remainder.count)]

            // A node is below `parent` as its child or through a parent link.
            var source = .childNamed(parent, name)
            if source != Missing and .nodes[source].prototype != Missing
            {
                source = Missing
            }

            let linked = .dag.linkedChild(parent, name)
            if linked != Missing
            {
                if linked == AmbiguousChild or (source != Missing and source != linked)
                {
                    return Missing
                }

                source = linked
            }

            if source == Missing or split == Swag.U64.Max
            {
                return source
            }

            offset += split + 1
            parent = source
        }

        return Missing
    }

    mtd appendAlias(link: DagParentLink, parent: u32)->u32 fail
    {
        let index = cast(u32, .nodes.count)
        var node  = .nodes[link.child]
        node.prototype       = link.child
        node.parent          = parent
        node.inheritMaterial = link.inheritMaterial
        node.depth           = parent == Missing ? 0 : .nodes[parent].depth + 1
        if node.depth > MaxHierarchyDepth
        {
            fail limitError("Maya hierarchy exceeds the depth limit of %", MaxHierarchyDepth)
        }

        try .addChild(parent, node.name, index)
        .dag.aliases.findOrAdd(link.child).value.add(index)
        .nodes.add(#move node)
        .paths.add(.nodes.toSlice(), index)
        return index
    }

    // Commands of a file never write to a node that a referenced file selected.
    mtd deselect()
    {
        .selected          = Missing
        .selectedShader    = Missing
        .selectedGenerator = Missing
        .selectedCurve     = Missing
        .selectedSkin      = Missing
    }

    private mtd readSelection() fail
    {
        .selected          = Missing
        .selectedShader    = Missing
        .selectedGenerator = Missing
        .selectedCurve     = Missing
        .selectedSkin      = Missing
        .references.selected = ""
        while .reader.token.isArgument()
        {
            let isFlag = .reader.token.isFlag()
            var name   = try .reader.take()
            if not isFlag
            {
                name = .references.qualify(name)
                .selected          = .findNode(name)
                .selectedShader    = .materialGraph.find(name)
                .selectedGenerator = .generators.find(name)
                .selectedCurve     = .animationStore.find(name)
                .selectedSkin      = .skinStore.find(name)
            }
        }
    }

    private mtd readConnection() fail
    {
        var source, destination: string = ""
        while .reader.token.isArgument()
        {
            let flag = .reader.token.isFlag()
            let text = try .reader.take()
            if flag
            {
                if text == "-l" or text == "-lock" or text == "-rd" or text == "-referenceDest"
                {
                    discard try .reader.take()
                }
            }
            else if source.count == 0
            {
                source = .references.resolve(.references.qualify(text))
            }
            else if destination.count == 0
            {
                destination = .references.resolve(.references.qualify(text))
            }
        }

        .materialGraph.connect(source, destination)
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

        if .references.selected.count != 0 and (name == ".ed" or name == ".edits")
        {
            try .readReferenceEdits()
            return
        }

        var index     = .selected
        var shader    = .selectedShader
        var generator = .selectedGenerator
        var curve     = .selectedCurve
        var skin      = .selectedSkin
        let dot       = Utf8.indexOf(name, '.')
        if dot != Swag.U64.Max and dot > 0
        {
            let owner = .references.qualify(name[until dot])
            index     = .findNode(owner)
            shader    = .materialGraph.find(owner)
            generator = .generators.find(owner)
            curve     = .animationStore.find(owner)
            skin      = .skinStore.find(owner)
            name      = name[dot until]
        }

        if shader != Missing
        {
            try .materialGraph.shaders[shader].read(name, ref .reader)
            return
        }

        if generator != Missing
        {
            try .generators.items[generator].read(name, ref .reader)
            return
        }

        if curve != Missing
        {
            try .animationStore.readAscii(curve, name, ref .reader)
            return
        }

        if skin != Missing
        {
            try .skinStore.readAscii(skin, name, ref .reader)
            return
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
        else if node.view != Missing
        {
            try .views[node.view].read(name, ref .reader)
        }
        else
        {
            try node.placement.read(name, ref .reader)
        }
    }

    mtd readUnits() fail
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

            case "-t", "-time":
                .animationStore.setTimeUnit(try .reader.take())

            default:
                break
            }
        }
    }

    mtd readUpAxis() fail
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

    // Reads the joint and offset connections before the DAG paths copy their nodes.
    mtd resolveTransforms()
    {
        for ref connection in .materialGraph.connections
        {
            let input = connection.destination.attribute
            switch input
            {
            case "is", "inverseScale", "isx", "isy", "isz",
                 "inverseScaleX", "inverseScaleY", "inverseScaleZ":
                let node = .findNode(connection.destination.node)
                if node == Missing
                {
                    continue
                }

                let source = .findNode(connection.source.node)
                let output = connection.source.attribute
                if source != Missing and
                   (input == "is" or input == "inverseScale") and
                   (output == "s" or output == "scale")
                {
                    .nodes[node].placement.scaleSource  = source
                    .nodes[node].placement.inverseScale = .nodes[source].placement.scale
                }
                else
                {
                    .unresolvedScale = true
                }

            case "opm", "offsetParentMatrix":
                if .findNode(connection.destination.node) != Missing
                {
                    .drivenOffset = true
                }

            default:
                break
            }
        }
    }

    // Names the parts of the joint and offset rules the file asks for and the import leaves out.
    private mtd const publishTransforms(scene: *Scene)
    {
        if .unresolvedScale
        {
            scene.noteIgnored("Maya driven joint inverse scale")
        }

        if .drivenOffset
        {
            scene.noteIgnored("Maya connected offsetParentMatrix")
        }

        for ref node in .nodes
        {
            let placement = ref node.placement
            if placement.compensates and placement.inverseScale != Vector3.One
            {
                if not placement.canCompensate()
                {
                    scene.noteIgnored("Maya segment scale compensation on a joint with pivots or shear")
                }
                else if placement.inverseScale.x == 0 or
                        placement.inverseScale.y == 0 or
                        placement.inverseScale.z == 0
                {
                    scene.noteIgnored("Maya segment scale compensation of a zero scale")
                }
            }

            if placement.hasOffset and not placement.inherits
            {
                scene.noteIgnored("Maya offsetParentMatrix on a node that does not inherit transforms")
            }
        }
    }

    // Names the construction history that would have to be baked, and the NURBS data left out.
    private mtd publishHistory(scene: *Scene)
    {
        if .evaluated.count != 0
        {
            scene.noteIgnored(.evaluated)
        }

        if .rationalNurbs
        {
            scene.noteIgnored("Maya rational NURBS weights")
        }

        if .trimmedNurbs
        {
            scene.noteIgnored("Maya NURBS trim curves")
        }

        for ref connection in .materialGraph.connections
        {
            let input = connection.destination.attribute
            if input != "i" and input != "inMesh" and input != "cr" and input != "create"
            {
                continue
            }

            let index = .findNode(connection.destination.node)
            if index == Missing or
               .nodes[index].shape == Missing or
               .shapes[.nodes[index].shape].intermediate
            {
                continue
            }

            let geometry = .geometry(.nodes[index].shape)
            if geometry.faceCount == 0 and geometry.curve.isEmpty()
            {
                let note = Format.toString("Maya history % of % needs baking", connection.source.node, .nodes[index].name)
                scene.noteIgnored(note.toString())
            }
        }
    }

    mtd build(options: ImportOptions, baseDirectory: maybe string, inputBytes: u64)->Scene fail
    {
        var included: Array!{bool}
        included.resize(.nodes.count)
        .skinStore.includeJoints(included.toSlice())
        for index in reversed(.nodes.count)
        {
            let node = ref .nodes[index]
            if node.shape != Missing
            {
                let geometry = .geometry(node.shape)
                let drawn    = not .shapes[node.shape].intermediate and
                               (geometry.faceCount > 0 or not geometry.curve.isEmpty())
                included[index] = included[index] or drawn
            }
            else if node.view != Missing
            {
                let view = ref .views[node.view]
                included[index] = included[index] or view.kind != .Camera or not .isStartupCamera(cast(u32, index))
            }

            if included[index] and node.parent != Missing
            {
                included[node.parent] = true
            }
        }

        var scene:     Scene
        let bindings = try .materialGraph.publish(me, ref scene, options, baseDirectory, inputBytes)
        var output:    Array!{u32}
        var areaNodes: Array!{u32}
        var domes:     Array!{u32}
        output.resize(.nodes.count)
        output.fill(Missing)
        var builder = MeshBuilder{options: options, meters: .meters}
        let up      = Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2).toMatrix4x4()
        var meshes: HashTable!{u64, Array!{MeshVariant}}
        for ref node, index in .nodes where included[index]
        {
            try checkImportCancellation("Maya")
            if scene.nodes.count >= Math.min(options.maxNodes, Swag.U32.Max)
            {
                fail limitError("Maya scene exceeds the limit of % nodes", options.maxNodes)
            }

            let outputIndex = cast(u32, scene.nodes.count)
            output[index] = outputIndex
            let parent = node.parent == Missing or not node.placement.inherits ? Missing : output[node.parent]
            var result = Node{name: node.name, visible: node.visible, hasMatrix: true}
            result.matrix = try node.placement.matrix(.meters, .degrees)
            if node.placement.hasOffset and node.placement.inherits
            {
                result.matrix = result.matrix.multiplied(try node.placement.offsetMatrix(.meters))
            }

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
                let source = .sourceNode(cast(u32, index))
                let skin   = .skinStore.binding(source)
                let useSource = not bindings.isEmpty() and
                                node.inheritMaterial and
                                not bindings[index].hasAssignment()
                let binding = cast(u32, useSource ? source : index)
                let morph   = .skinStore.morph(source)
                result.mesh = try .meshVariant(ref scene, ref builder, ref meshes, bindings.toSlice(), node, binding, skin, morph)
            }
            else if node.view != Missing
            {
                let view = ref .views[node.view]
                if view.kind == .Camera
                {
                    result.camera = cast(u32, scene.cameras.count)
                    scene.cameras.add(try view.buildCamera(node.name, .meters))
                }
                else if view.kind == .Ambient or view.kind == .Dome
                {
                    view.publishNotes(ref scene)
                    domes.add(cast(u32, index))
                }
                else
                {
                    view.publishNotes(ref scene)
                    result.light = cast(u32, scene.lights.count)
                    scene.lights.add(view.buildLight(node.name, .degrees))
                    if view.kind == .Area
                    {
                        areaNodes.add(outputIndex)
                    }
                }
            }

            scene.nodes.add(#move result)
        }

        try publishEnvironment(me, ref scene, domes.toSlice(), options, baseDirectory, inputBytes)
        if scene.meshes.isEmpty() and
           scene.cameras.isEmpty() and
           scene.lights.isEmpty() and
           not scene.environment.isValid()
        {
            fail UnsupportedFormatError{"Maya scene has no supported polygon mesh, camera or light"}
        }

        try sizeAreaLights(ref scene, areaNodes.toSlice(), .meters)
        if builder.holesLeft
        {
            scene.noteIgnored("Maya polygon hole outside its face")
        }

        .publishTransforms(ref scene)
        .publishHistory(ref scene)
        .dag.publish(ref scene)
        .generators.publish(ref scene)
        try .skinStore.publish(ref scene, output.toSlice())
        try .animationStore.publish(me, ref scene, output.toSlice(), .zUp, options.maxNodes)

        // The joint copies of the additional DAG paths also copy their baked motion.
        try .skinStore.publishInstances(me, ref scene, output.toSlice(), options, .zUp)
        for ref note in .references.notes
        {
            scene.noteIgnored(note.toString())
        }

        .dag.publishUnplaced(me, ref scene)
        return scene
    }

    private mtd const meshVariant(scene: *Scene, builder: *MeshBuilder, meshes: *HashTable!{u64, Array!{MeshVariant}}, bindings: [..] const MeshMaterialBindings, node: *const DagNode, bindingIndex: u32, skin: maybe *const SkinBinding, morph: maybe *const MorphBinding)->u32 fail
    {
        let binding  = bindings.count != 0 ? ref bindings[bindingIndex] : null
        let fallback = binding ? binding.fallback : NoMaterial
        let shape    = .shapes[node.shape].source != Missing ? .shapes[node.shape].source : node.shape
        var key      = Math.make64(shape, fallback)
        if binding and not binding.faces.isEmpty()
        {
            let faces = binding.faces.toSlice()
            let bytes = Swag.makeSlice(cast([*] const u8, faces.buffer), faces.count * #sizeof(u32))
            key = Hash.xxHash64(bytes, key)
        }

        let variants = ref meshes.findOrAdd(key).value
        for variant in variants where variant.shape == shape and variant.skin == skin and variant.morph == morph
        {
            if not binding or
               (bindings[variant.binding].fallback == fallback and
                bindings[variant.binding].faces.toSlice() == binding.faces.toSlice())
            {
                return variant.mesh
            }
        }

        let geometry = .geometry(node.shape)
        if .shapes[node.shape].smoothed
        {
            let note = Format.toString("Maya smooth mesh preview on mesh % drawn as its cage", node.name)
            scene.noteIgnored(note.toString())
        }

        if not geometry.curve.isEmpty()
        {
            let mesh  = cast(u32, scene.meshes.count)
            var lines = MarkSet{kind: .Lines}
            for point, index in geometry.curve
            {
                lines.positions.add(point * .meters)
                if index
                {
                    lines.indices.add([cast(u32, index - 1), cast(u32, index)])
                }
            }

            var curve = Mesh{name: node.name}
            curve.marks.add(#move lines)
            scene.meshes.add(#move curve)
            variants.add({shape, bindingIndex, mesh, skin, morph})
            return mesh
        }

        let normals = geometry.normalsNote()
        if normals != ""
        {
            scene.noteIgnored(normals)
        }

        if geometry.otherColors
        {
            scene.noteIgnored("Maya color sets after the first")
        }

        if geometry.moreUv.count + (geometry.uv.isEmpty() ? 0 : 1) > 4
        {
            scene.noteIgnored("Maya UV sets after the fourth")
        }

        var parts = try builder.build(geometry, node.name, binding, skin, morph)
        try builder.issue.report(scene, builder.options, "Maya", node.name)
        var mesh = NoMesh
        if not parts.isEmpty()
        {
            mesh = cast(u32, scene.meshes.count)
            var built = Mesh{name: node.name, primitives: #move parts}
            if morph
            {
                built.weights = morph.weights
            }

            scene.meshes.add(#move built)
        }

        variants.add({shape, bindingIndex, mesh, skin, morph})
        return mesh
    }
}
