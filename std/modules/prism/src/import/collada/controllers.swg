#global #[Swag.StrictSafety]
#global namespace Collada

using Core, Core.Math, Prism.Usd

// Controllers that follow each other from a placed mesh to its geometry.
private const MaxControllers = 8_u32

private const MaxJoints = cast(u64, Swag.U16.Max)

// The joints that a mesh follows.
struct SkinBinding
{
    names:     Array!{string}        // One per joint.
    isById:    bool                  // Whether `names` are identifiers rather than the `sid` of nodes.
    matrices:  Array!{Matrix4x4}     // From the mesh to each joint, for row vectors.
    bindShape: Matrix4x4             // From the mesh to the space it was bound in, for row vectors.
    weights:   JointInfluences       // Joint `names.count` stands for the bind shape, joint -1 of the file.
    usesBind:  bool                  // Whether a weight is on the bind shape.
}

// The shapes that a mesh blends.
struct MorphBinding
{
    targets:    Array!{u32}         // `geometry` elements.
    weights:    u32 = NoElement     // `source` element of the weights.
    isRelative: bool                // Whether the targets hold offsets rather than whole shapes.
}

// A geometry with what deforms it.
struct Deformation
{
    geometry: u32 = NoElement
    skin:     u32 = NoElement     // `skin` element.
    morph:    u32 = NoElement     // `morph` element.
}

impl Deformation
{
    // Follows the source `element` of a mesh, a geometry or a controller.
    func read(document: *const Document, element: u32)->Deformation
    {
        var result: #returntype
        var current = element
        for _ in MaxControllers
        {
            if current == NoElement
            {
                return result
            }

            if document.name(current) == "geometry"
            {
                result.geometry = current
                return result
            }

            let skin  = document.child(current, "skin")
            let morph = document.child(current, "morph")
            result.skin  = result.skin == NoElement ? skin : result.skin
            result.morph = result.morph == NoElement ? morph : result.morph
            let holder = skin == NoElement ? morph : skin
            current = holder == NoElement ? NoElement : document.find(document.attribute(holder, "source"))
        }

        return result
    }
}

impl SkinBinding
{
    // Reads the `skin` element, over a mesh of `pointCount` positions.
    func read(document: *const Document, element: u32, pointCount: u64)->SkinBinding fail
    {
        var result: #returntype
        result.bindShape = Matrix4x4.createIdentity()
        let bind = document.child(element, "bind_shape_matrix")
        if bind != NoElement
        {
            result.bindShape = matrixOf((try document.floats(bind)).toSlice())
        }

        for input in document.children(document.child(element, "joints"), "input")
        {
            let origin = document.target(input, "source", "source")
            if origin == NoElement
            {
                continue
            }

            switch document.attribute(input, "semantic")
            {
            case "JOINT":
                let source = try Source.read(document, origin, asNames: true)
                result.names  = source.names
                result.isById = document.child(origin, "IDREF_array") != NoElement

            case "INV_BIND_MATRIX":
                let source = try Source.read(document, origin)
                if source.width < 16
                {
                    fail invalidError("COLLADA skin of \"%\" has bind matrices of % numbers", shown(document.label(document.parent(element))), source.width)
                }

                for index in source.count
                {
                    result.matrices.add(result.bindShape.multiplied(source.matrix(index)))
                }

            default:
                break
            }
        }

        if result.names.count >= MaxJoints
        {
            fail limitError("COLLADA skin of \"%\" exceeds the limit of % joints", shown(document.label(document.parent(element))), MaxJoints)
        }

        while result.matrices.count < result.names.count
        {
            result.matrices.add(result.bindShape)
        }

        try result.readWeights(document, element, pointCount)
        return result
    }

    private mtd readWeights(document: *const Document, element: u32, pointCount: u64) fail
    {
        let owner  = document.parent(element)
        let holder = document.child(element, "vertex_weights")
        var stride = 0_u32
        var joint  = NoElement
        var weight = NoElement
        var weights: Source
        for input in document.children(holder, "input")
        {
            let offset = Math.min(try document.count(input, "offset", 0), 64_u32)
            stride = Math.max(stride, offset + 1)
            if document.attribute(input, "semantic") == "JOINT"
            {
                joint = offset
            }
            else if document.attribute(input, "semantic") == "WEIGHT"
            {
                weight = offset
                let origin = document.target(input, "source", "source")
                if origin != NoElement
                {
                    weights = try Source.read(document, origin)
                }
            }
        }

        var counts:  Array!{s32}
        var indices: Array!{s32}
        let countList = document.child(holder, "vcount")
        let indexList = document.child(holder, "v")
        if joint == NoElement or
           weight == NoElement or
           countList == NoElement or
           indexList == NoElement
        {
            return
        }

        try document.readIntegers(countList, ref counts)
        try document.readIntegers(indexList, ref indices)
        var influences: Array!{JointInfluence}
        var next = 0_u64
        for count, point in counts
        {
            if count < 0 or cast(u64, count) > (indices.count - next) / stride
            {
                fail invalidError("COLLADA skin of \"%\" has fewer weights than its vertices ask for", shown(document.label(owner)))
            }

            for _ in count
            {
                let bone  = indices[next + joint]
                let index = indices[next + weight]
                next += stride

                if point >= pointCount
                {
                    continue
                }

                if bone < -1 or
                   (bone >= 0 and cast(u64, bone) >= .names.count) or
                   index < 0 or
                   cast(u64, index) >= weights.count
                {
                    fail invalidError("COLLADA skin of \"%\" refers to joint % of % and weight % of %",
                                      shown(document.label(owner)),
                                      bone,
                                      .names.count,
                                      index,
                                      weights.count)
                }

                let value = weights.at(cast(u64, index), 0)
                if value > 0
                {
                    // A joint of -1 leaves its share where the mesh was bound.
                    .usesBind = .usesBind or bone == -1
                    influences.add({cast(u32, point), bone == -1 ? cast(u32, .names.count) : cast(u32, bone), value})
                }
            }
        }

        .weights = JointInfluences.create(ref influences, pointCount)
    }
}

impl MorphBinding
{
    // Reads the `morph` element. Targets that are not in the document are left out with their weight
    // only when nothing follows them, so that the others keep theirs.
    func read(document: *const Document, element: u32)->MorphBinding fail
    {
        var result: #returntype
        result.isRelative = document.attribute(element, "method") == "RELATIVE"
        for input in document.children(document.child(element, "targets"), "input")
        {
            let origin = document.target(input, "source", "source")
            if origin == NoElement
            {
                continue
            }

            switch document.attribute(input, "semantic")
            {
            case "MORPH_TARGET":
                let source = try Source.read(document, origin, asNames: true)
                for name in source.names
                {
                    let target = Deformation.read(document, document.find(name)).geometry
                    if target == NoElement
                    {
                        fail invalidError("COLLADA morph target \"%\" is not in the document", shown(name))
                    }

                    result.targets.add(target)
                }

            case "MORPH_WEIGHT":
                result.weights = origin

            default:
                break
            }
        }

        return result
    }

    // Returns the weight of each target, zero for those without one.
    func weightsOf(document: *const Document, source: u32, count: u64)->Array!{f32} fail
    {
        var result: #returntype
        if source != NoElement
        {
            result = (try Source.read(document, source)).values
        }

        result.resize(count)
        return result
    }
}

// The nodes that joints can name, found once for each skeleton.
struct JointFinder
{
    #[Swag.View]
    document: *const Document

    private
    {
        tables: Array!{HashTable!{string, u32}}     // Nodes of each skeleton by `sid`.
        roots:  HashTable!{u32, u32}     // Index in `tables` of each root element.
    }
}

impl JointFinder
{
    // Returns the node element of the joint `name`, looked for under the nodes `skeletons` then in
    // `scene`, or `NoElement`.
    mtd find(name: string, isById: bool, skeletons: [..] const u32, scene: u32)->u32
    {
        let document = .document
        if isById
        {
            let result = document.find(name)
            return result != NoElement and document.name(result) == "node" ? result : NoElement
        }

        for root in skeletons
        {
            if let known = .tables[.tableOf(root)].tryFind(name)
            {
                return known.value
            }
        }

        if scene != NoElement
        {
            if let known = .tables[.tableOf(scene)].tryFind(name)
            {
                return known.value
            }
        }

        return NoElement
    }

    // Lists the nodes from `root` down, level by level: the first of a name is the one it stands for.
    private mtd tableOf(root: u32)->u32
    {
        if let known = .roots.tryFind(root)
        {
            return known.value
        }

        let document = .document
        var table: HashTable!{string, u32}
        var level: Array!{u32}
        level.add(root)
        while not level.isEmpty()
        {
            var below: Array!{u32}
            for node in level
            {
                let sid = document.attribute(node, "sid")
                if sid.count and not table.contains(sid)
                {
                    table.add(sid, node)
                }

                below.add(document.children(node, "node").toSlice())
            }

            level = #move below
        }

        // Some exporters name the joints by the names of their nodes.
        level.add(root)
        while not level.isEmpty()
        {
            let node = level.popBack()
            for name in [document.attribute(node, "id"), document.attribute(node, "name")] where name.count and not table.contains(name)
            {
                table.add(name, node)
            }

            level.add(document.children(node, "node").toSlice())
        }

        let result = cast(u32, .tables.count)
        .tables.add(#move table)
        .roots.add(root, result)
        return result
    }
}
