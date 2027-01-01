#global namespace Fbx

using Core, Core.Math, Swag

// Models nested deeper than this are refused: poses are computed by walking the hierarchy.
private const MaxHierarchyDepth = 1024_u32

// Joints over all skins, one bind matrix each.
private const MinSkinJoints = 1024 * 1024_u64
private func maxSkinJoints()->u64 => hostLimit(MinSkinJoints, 128)

// Entries over the material lists of all distinct meshes.
private const MinMaterialSlots = 16 * 1024 * 1024_u64
private func maxMaterialSlots()->u64 => hostLimit(MinMaterialSlots, 16)

private const LightTypeProperty = "LightType"

// The type of the lights with a surface, after those of the point, directional and spot lights.
private const AreaLight = 3_s64

// One `Model` object and the scene node it became.
struct ModelEntry
{
    object:    u32
    parent:    u32 = Missing     // Index in `SceneBuilder.models`.
    node:      u32 = Missing
    depth:     u32
    transform: ModelTransform
    levels:    u32      // Child models seen so far, when the model is a group of levels of detail.
    hasShown:  bool     // Whether one of them already stands for the group.
    isHidden:  bool     // Whether the model is a level of detail that does not show.
}

// A mesh built from a geometry for one list of materials.
private struct BuiltMesh
{
    geometry:  u32
    materials: Array!{u32}      // Material object of each slot.
    mesh:      u32 = NoMesh     // Scene mesh, or `NoMesh` when the geometry has no triangle.
    clusters:  Array!{Cluster}
    targets:   Array!{ShapeTarget}
    ownJoint:  bool     // Whether vertices follow the node placing the mesh.
    sameGeometry: u32      // Entry of the same geometry built before this one, or `Missing`.
}

// The geometry of a mesh for one list of materials, before its materials join the scene.
#[Swag.NoCopy]
private struct MeshShape
{
    geometry:  u32
    materials: Array!{u32}     // Material object of each slot.
    source:    GeometrySource
    parts:     Array!{MeshPart}
    slots:     Array!{u32}     // Material slot of each part.
    clusters:  Array!{Cluster}
    targets:   Array!{ShapeTarget}
    weights:   Array!{f32}     // Weight of each target at rest.
    ownJoint:  bool            // Whether vertices follow the node placing the mesh.
    tangents:  bool            // Whether the parts have the tangents of the file.
    isBuilt:   bool
    used:      MeshBudget     // What the parts take from the budget of the scene.
    issue:     PolygonIssue     // First polygon cut approximately.
}

// A mesh placed by a node.
private struct Placement
{
    node:      u32
    built:     u32           // Index in `SceneBuilder.built`.
    geometric: Matrix4x4     // From the mesh to its model, for row vectors.
}

// A mesh with morph targets placed by a node, which weight curves animate.
struct MorphPlacement
{
    node:    u32
    targets: Array!{ShapeTarget}
}

// Builds a scene from the objects of a document.
#[Swag.NoCopy]
struct SceneBuilder
{
    graph:      *const ObjectGraph
    options:    ImportOptions
    scene:      *Scene
    space:      SceneSpace
    models:     Array!{ModelEntry}     // Parents before children.
    modelOf:    Array!{u32}            // Index in `models` of each object, or `Missing`.
    materials:  MaterialLibrary
    budget:     MeshBudget
    built:      Array!{BuiltMesh}
    builtOf:    HashTable!{u32, u32}     // Latest entry of `built` of each geometry.
    placements: Array!{Placement}
    morphs:     Array!{MorphPlacement}
    slots:      u64     // Material slots the distinct meshes hold.
    shapes:     Array!{MeshShape}     // Meshes built ahead of their models.
    nextShape:  u64     // First of `shapes` not taken yet.
    nextModel:  u32     // First model whose meshes were not looked at to build them ahead.
    placed:     HashTable!{u32, Array!{u32}}     // Scene cameras or lights each attribute object became.
}

impl SceneBuilder
{
    mtd run() fail
    {
        try .orderModels()
        try .addNodes()
        if .graph.hidesTextures
        {
            .scene.noteIgnored(IgnoredLayers)
        }

        .noteConstraints()

        .decodeImages()
        for index in .models.count
        {
            try checkImportCancellation("FBX")
            try .addAttributes(cast(u32, index))
        }

        try .addSkins()
    }

    private mtd addNode(node: #move Node, parent: u32)->u32 fail
    {
        if .scene.nodes.count >= .options.maxNodes
        {
            fail limitError("FBX scene exceeds the limit of % nodes", .options.maxNodes)
        }

        let index = cast(u32, .scene.nodes.count)
        .scene.nodes.add(#move node)
        if parent == Missing
        {
            .scene.roots.add(index)
        }
        else
        {
            .scene.nodes[parent].children.add(index)
        }

        return index
    }

    // Lists the models from the roots down. A model connected to several models keeps the first as
    // its parent. One that no root reaches is part of a cycle.
    private mtd orderModels() fail
    {
        let graph = .graph
        var parents: Array!{u32}     // Parent object of each model object.
        var pending: Array!{ModelEntry}
        var total:   u64
        parents.resize(graph.objects.count)
        .modelOf.resize(graph.objects.count)
        for index in graph.objects.count
        {
            .modelOf[index] = Missing
            parents[index]  = Missing
            if graph.objects[index].kind != .Model
            {
                continue
            }

            total += 1
            for link in graph.parentsOf(cast(u32, index)) where not link.property.count and graph.objects[link.object].kind == .Model
            {
                parents[index] = link.object
                break
            }
        }

        if total > .options.maxNodes
        {
            fail limitError("FBX scene exceeds the limit of % nodes", .options.maxNodes)
        }

        for index in reversed(graph.objects.count)
        {
            if graph.objects[index].kind == .Model and parents[index] == Missing
            {
                pending.add({object: cast(u32, index)})
            }
        }

        while not pending.isEmpty()
        {
            var entry = pending.popBack()
            if entry.depth >= MaxHierarchyDepth
            {
                fail limitError("FBX models are nested deeper than the limit of %", MaxHierarchyDepth)
            }

            let index = cast(u32, .models.count)
            entry.transform        = ModelTransform.read(graph, entry.object)
            .modelOf[entry.object] = index
            .models.add(entry)

            // A connection written twice lists its child twice, so a child is queued once.
            for link in reversed(graph.childrenOf(entry.object)) where parents[link.object] == entry.object
            {
                parents[link.object] = Missing
                pending.add({object: link.object, parent: index, depth: entry.depth + 1})
            }
        }

        if .models.count != total
        {
            fail invalidError("FBX models form a cycle")
        }
    }

    // Adds one node per model, under a node that converts the space of the file when it differs.
    private mtd addNodes() fail
    {
        let graph = .graph
        var root  = Missing
        if not .space.isIdentity()
        {
            root = try .addNode(.spaceNode(), Missing)
        }

        for ref entry in .models
        {
            var parentScale = Vector3{1, 1, 1}
            var parentNode  = root
            if entry.parent != Missing
            {
                parentScale = .models[entry.parent].transform.scale
                parentNode  = .models[entry.parent].node
            }

            let local = entry.transform.rest(parentScale)
            if not local.position.isFinite()
            {
                fail invalidError("FBX model % has a transform that is not finite", .graph.idOf(entry.object))
            }

            with var node: Node
            {
                .name        = graph.nameOf(entry.object)
                .translation = local.position
                .rotation    = local.rotation
                .scale       = local.scale
                .visible     = graph.realProperty(entry.object, "Visibility", 1) != 0
            }

            if entry.parent != Missing and graph.classOf(.models[entry.parent].object) == "LodGroup"
            {
                entry.isHidden = not .takeLevel(ref .models[entry.parent])
                node.visible   = node.visible and not entry.isHidden
            }

            entry.node = try .addNode(#move node, parentNode)
        }
    }

    // Counts one more level of detail of `group`, and returns whether it shows. A level always shows
    // or hides when the file says so, and the nearest of the others stands for all of them.
    private mtd const takeLevel(group: *ModelEntry)->bool
    {
        const Shown  = 1
        const Hidden = 2
        let attribute = .graph.childOf(group.object, .Attribute)
        let name      = Format.toString("DisplayLevels|Level%", group.levels)
        let display   = attribute == Missing ? 0 : .graph.integerProperty(attribute, name, 0)
        group.levels += 1
        if display == Shown or display == Hidden
        {
            return display == Shown
        }

        defer group.hasShown = true
        return not group.hasShown
    }

    // Returns the node that takes the space of the file to Prism's.
    private mtd const spaceNode()->Node
    {
        var node: Node
        let matrix = .space.matrix()
        if .space.axes.determinant() < 0
        {
            // A mirrored space is not a rotation and a scale.
            node.matrix    = matrix
            node.hasMatrix = true
            return node
        }

        node.scale    = {.space.meters, .space.meters, .space.meters}
        node.rotation = .space.rotation()
        return node
    }

    // Places what is attached to model `index`: meshes, a camera or a light.
    private mtd addAttributes(index: u32) fail
    {
        let graph     = .graph
        let model     = .models[index].object
        let slots     = .slotsOf(model)
        let geometric = ModelTransform.readGeometric(graph, model)
        for link in graph.childrenOf(model)
        {
            if link.property == "LookAtProperty"
            {
                .scene.noteIgnored("FBX LookAtProperty targets of cameras and lights")
            }

            switch graph.objects[link.object].kind
            {
            case .Geometry:
                .noteDeformers(link.object)
                switch graph.classOf(link.object)
                {
                case "Mesh", "NurbsSurface", "Line": try .placeMesh(index, link.object, slots, geometric)
                case "NurbsCurve": .scene.skippedPrimitives += 1
                case "Shape":      break
                default:           .scene.noteIgnored(Format.toString("FBX % geometry", validName(graph.classOf(link.object))))
                }

            case .Attribute:
                try .placeAttribute(index, link.object)

            default:
                break
            }
        }
    }

    // Says which deformers of geometry `geometry` move nothing in the scene.
    private mtd noteDeformers(geometry: u32)
    {
        let graph   = .graph
        let isPatch = graph.classOf(geometry) == "NurbsSurface"
        for link in graph.childrenOf(geometry) where graph.objects[link.object].kind == .Deformer
        {
            let class = graph.classOf(link.object)
            if class != "Skin" and class != "BlendShape"
            {
                .scene.noteIgnored(Format.toString("FBX % deformer", validName(class)))
            }
            else if isPatch
            {
                .scene.noteIgnored(Format.toString("FBX % deformer of a NURBS surface", validName(class)))
            }
        }
    }

    // Says which constraints of the file are left out: the models keep the transforms the file
    // stores for them.
    private mtd noteConstraints()
    {
        let graph = .graph
        for ref object in graph.objects
        {
            if object.element != Missing and graph.document.elements[object.element].name == "Constraint"
            {
                .scene.noteIgnored(Format.toString("FBX % constraint", validName(object.class)))
            }
        }
    }

    // Starts to decode the images of the materials in use.
    private mtd decodeImages()
    {
        let graph = .graph
        var textures: Array!{u32}
        var isSeen:   Array!{bool}
        isSeen.resize(graph.objects.count)
        for ref model in .models
        {
            for link in graph.childrenOf(model.object) where graph.objects[link.object].kind == .Material and not isSeen[link.object]
            {
                isSeen[link.object] = true
                for texture in graph.childrenOf(link.object) where graph.objects[texture.object].kind == .Texture and not isSeen[texture.object]
                {
                    isSeen[texture.object] = true
                    textures.add(texture.object)
                }
            }
        }

        .materials.images.decodeAhead(textures)
    }

    // Returns the material object of each slot of model object `model`.
    private mtd const slotsOf(model: u32)->Array!{u32}
    {
        var result: #returntype
        for link in .graph.childrenOf(model) where .graph.objects[link.object].kind == .Material
        {
            result.add(link.object)
        }

        return result
    }

    // Places geometry `object` on model `index`, on a node of its own when the model gives the
    // geometry a transform its children do not have.
    private mtd placeMesh(index, object: u32, slots: Array!{u32}, geometric: Transform3) fail
    {
        let built = try .meshOf(index, object, slots)
        let mesh  = .built[built].mesh
        if mesh == NoMesh
        {
            return
        }

        var node = .models[index].node
        if geometric != Transform3.Identity or .scene.nodes[node].mesh != NoMesh
        {
            with var holder: Node
            {
                .name        = me.scene.nodes[node].name
                .translation = geometric.position
                .rotation    = geometric.rotation
                .scale       = geometric.scale
            }

            node = try .addNode(#move holder, node)
        }

        .scene.nodes[node].mesh = mesh
        .placements.add({node, built, geometric.toMatrix4x4()})
        if not .built[built].targets.isEmpty()
        {
            .morphs.add({node, .built[built].targets})
        }
    }

    // Returns the index in `built` of geometry `object` with the materials in `slots`, building it
    // once for all the models that share both. Model `index` places it.
    private mtd meshOf(index, object: u32, slots: Array!{u32})->u32 fail
    {
        let known = .findBuilt(object, slots)
        if known != Missing
        {
            return known
        }

        .slots += slots.count
        if .slots > maxMaterialSlots() or .built.count >= .options.maxNodes
        {
            fail limitError("FBX scene holds too many distinct meshes or materials")
        }

        if .graph.classOf(object) == "Line"
        {
            return try .addLines(object, slots)
        }

        var shape     = try .shapeOf(index, object, slots)
        let source    = ref shape.source
        let partSlots = ref shape.slots
        var result    = BuiltMesh{geometry: object, materials: slots}
        if shape.issue.reason != .None
        {
            let name = .graph.nameOf(object)
            try shape.issue.report(.scene, .options, "FBX", name)
        }

        if not shape.parts.isEmpty()
        {
            var mesh: Mesh
            mesh.name = .graph.nameOf(object)
            for ref part, position in shape.parts
            {
                let slot = partSlots[position]
                part.primitive.material = slot < slots.count ? .materials.resolve(slots[slot], source) : NoMaterial
                mesh.primitives.add(#move part.primitive)
            }

            mesh.weights    = #move shape.weights
            result.ownJoint = shape.ownJoint
            result.clusters = #move shape.clusters
            result.targets  = #move shape.targets
            result.mesh     = cast(u32, .scene.meshes.count)
            .scene.meshes.add(#move mesh)
        }

        let added = .addBuilt(#move result)
        return added
    }

    // Returns the index in `built` of geometry `object` with the materials in `slots`, or `Missing`.
    private mtd const findBuilt(object: u32, slots: Array!{u32})->u32
    {
        var known = .builtOf.getOrDefault(object, Missing)
        while known != Missing and .built[known].materials != slots
        {
            known = .built[known].sameGeometry
        }

        return known
    }

    private mtd addBuilt(mesh: #move BuiltMesh)->u32
    {
        let index = cast(u32, .built.count)
        mesh.sameGeometry = .builtOf.getOrDefault(mesh.geometry, Missing)
        .builtOf[mesh.geometry] = index
        .built.add(#move mesh)
        return index
    }

    // Builds the polylines of geometry `object`, drawn with the first of the materials in `slots`,
    // and returns their index in `built`.
    private mtd addLines(object: u32, slots: Array!{u32})->u32 fail
    {
        let graph  = .graph
        var source = try GeometrySource.readLines(graph, object, .options)
        with var marks: MarkSet
        {
            .kind      = .Lines
            .material  = slots.isEmpty() ? NoMaterial : me.materials.resolve(slots[0], ref source)
            .positions = source.points
        }

        for line in source.polygons
        {
            for corner in line.first + 1 until line.first + line.count
            {
                marks.indices.add([source.corners[corner - 1], source.corners[corner]])
            }
        }

        var result = BuiltMesh{geometry: object, materials: slots}
        if not marks.indices.isEmpty()
        {
            if marks.positions.count > .budget.vertices or marks.indices.count > .budget.indices
            {
                fail limitError("FBX scene exceeds the limits of % vertices and % indices", .options.maxVertices, .options.maxIndices)
            }

            .budget.vertices -= marks.positions.count
            .budget.indices  -= marks.indices.count
            var mesh: Mesh
            mesh.name = graph.nameOf(object)
            mesh.marks.add(#move marks)
            result.mesh = cast(u32, .scene.meshes.count)
            .scene.meshes.add(#move mesh)
        }

        let added = .addBuilt(#move result)
        return added
    }

    // Returns the built shape of geometry `object`, made ahead when it could be. The budget always
    // decreases in the order of the models, so a scene beyond a limit fails at the same mesh.
    private mtd shapeOf(index, object: u32, slots: Array!{u32})->MeshShape fail
    {
        if .nextShape == .shapes.count
        {
            .buildAhead(index)
        }

        let graph = .graph
        var result: #returntype
        if .nextShape < .shapes.count and
           isSameMesh(.shapes[.nextShape].geometry, .shapes[.nextShape].materials, object, slots)
        {
            result     = #move .shapes[.nextShape]
            .nextShape += 1
        }

        if not result.isBuilt
        {
            result = {geometry: object, materials: slots, source: try GeometrySource.read(graph, object, .options)}
        }

        // Reading the materials adds their images to the scene, in the order of the models too.
        let tangents = graph.member(object, "LayerElementTangent") != Missing and
                       .readsTangents(slots, ref result.source, try result.source.usedSlots(cast(u32, slots.count)))
        if result.isBuilt and result.tangents == tangents and .budget.covers(result.used)
        {
            .budget.take(result.used)
            return result
        }

        if result.isBuilt
        {
            result = {geometry: object, materials: slots, source: try GeometrySource.read(graph, object, .options)}
        }

        result.tangents = tangents
        try result.build(graph, ref .budget)
        return result
    }

    // Builds the next meshes together, from those of model `index`. One that fails is left for
    // `shapeOf` to build again when its turn comes, and to report.
    private mtd buildAhead(index: u32)
    {
        // Keep what is built ahead small beside the machine.
        let maxShapes  = Math.max(cast(u64, Swag.workerCount()) * 4, 64)
        let maxCorners = hostLimit(1024 * 1024, 2048)
        .shapes.clear()
        .nextShape = 0
        let graph   = .graph
        var corners = 0_u64
        var model   = Math.max(index, .nextModel)
        while model < .models.count and .shapes.count < maxShapes and corners < maxCorners
        {
            let object = .models[model].object
            let slots  = .slotsOf(object)
            for link in graph.childrenOf(object) where graph.objects[link.object].kind == .Geometry and graph.classOf(link.object) == "Mesh"
            {
                if .isKnown(link.object, slots)
                {
                    continue
                }

                corners += graph.document.numberCount(graph.member(link.object, "PolygonVertexIndex"))
                var tangents = false
                for slot in slots
                {
                    tangents = tangents or .materials.mayReadTangents(slot)
                }

                .shapes.add({geometry: link.object, materials: slots, tangents: tangents})
            }

            model += 1
        }

        .nextModel = model
        if .shapes.count < 2 or Swag.workerCount() < 2 or corners < NumbersPerPiece
        {
            return
        }

        let builder = me
        runPieces(.shapes.count, func|builder|(piece)
        {
            let shape = ref builder.shapes[piece]
            catch shape.readAndBuild(builder.graph, builder.options, builder.budget)
            {
                return
            }
            shape.isBuilt = true
        })
    }

    // Reports whether two placements of a geometry share one mesh.
    private func isSameMesh(geometry: u32, materials: Array!{u32}, object: u32, slots: Array!{u32})->bool
        => geometry == object and materials == slots

    // Reports whether the mesh of `object` with `slots` is built or about to be.
    private mtd const isKnown(object: u32, slots: Array!{u32})->bool
    {
        if .findBuilt(object, slots) != Missing
        {
            return true
        }

        for ref shape in .shapes where isSameMesh(shape.geometry, shape.materials, object, slots)
        {
            return true
        }

        return false
    }

    // Reports whether one of the materials `source` shows turns a texture along the tangents of its
    // first coordinate set.
    private mtd readsTangents(slots: Array!{u32}, source: *const GeometrySource, used: Array!{bool})->bool
    {
        for slot, index in slots where used[index]
        {
            let set = .materials.tangentSet(slot, source)
            if set != Missing
            {
                return set == 0
            }
        }

        return false
    }

    // Adds one skin per node placing a skinned mesh, once every bone has its node.
    private mtd addSkins() fail
    {
        var remaining = maxSkinJoints()
        for placement in .placements where not .built[placement.built].clusters.isEmpty()
        {
            let built = ref .built[placement.built]
            let count = built.clusters.count + (built.ownJoint ? 1 : 0)
            if count > remaining
            {
                fail limitError("FBX scene exceeds the limit of % skin joints", maxSkinJoints())
            }

            remaining -= count
            with var skin: Skin
            {
                .name = me.scene.meshes[built.mesh].name
                .joints.reserve(count)
                .inverseBindMatrices.reserve(count)
            }

            for cluster in built.clusters
            {
                skin.joints.add(.models[.modelOf[cluster.bone]].node)
                skin.inverseBindMatrices.add(placement.geometric.multiplied(cluster.inverseBind))
            }

            if built.ownJoint
            {
                skin.joints.add(placement.node)
                skin.inverseBindMatrices.add(Matrix4x4.createIdentity())
            }

            .scene.nodes[placement.node].skin = cast(u32, .scene.skins.count)
            .scene.skins.add(#move skin)
        }
    }

    // Places the camera or the light `attribute` on model `index`. FBX cameras look along X and
    // its lights shine along -Y, so a turned node brings them to Prism's -Z.
    private mtd placeAttribute(index, attribute: u32) fail
    {
        let graph  = .graph
        let parent = .models[index].node
        var node   = Node{name: .scene.nodes[parent].name}

        // A geometric transform places what the model holds, a camera or a light as well as a mesh.
        let geometric = ModelTransform.readGeometric(graph, .models[index].object)
        node.translation = geometric.position
        switch graph.classOf(attribute)
        {
        case "Camera":
            node.rotation = geometric.rotation.multiply(Quaternion.fromAxisAngle(Vector3.UnitY, -Math.ConstF32.Pi / 2))
            node.camera   = cast(u32, .scene.cameras.count)
            var camera = .cameraOf({graph, attribute})
            camera.name = node.name
            .scene.cameras.add(#move camera)
            .place(attribute, node.camera)

        case "Light":

            // Kind 4, a light that fills a volume, states neither its shape nor how far it shines.
            let kind = graph.integerProperty(attribute, LightTypeProperty, 0)
            if kind < 0 or kind > AreaLight
            {
                .scene.noteIgnored(kind == AreaLight + 1 ? "FBX volume light" : "FBX light of an unknown type")
                return
            }

            node.rotation = geometric.rotation.multiply(Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2))
            node.light    = cast(u32, .scene.lights.count)
            var light = .lightOf({graph, attribute})
            light.name = node.name
            if kind == AreaLight
            {
                .sizeLight(ref light, geometric.toMatrix4x4().multiplied(.worldOf(index)))
            }

            .scene.lights.add(#move light)
            .place(attribute, node.light)

        default:
            return
        }

        discard try .addNode(#move node, parent)
    }

    // Remembers that camera or light `index` of the scene comes from `attribute`.
    private mtd place(attribute, index: u32)
    {
        if not .placed.contains(attribute)
        {
            .placed.add(attribute, {})
        }

        .placed[attribute].add(index)
    }

    // Returns the transform of model `index` to world space at rest.
    private mtd const worldOf(index: u32)->Matrix4x4
    {
        var result = Matrix4x4.createIdentity()
        var model  = index
        while model != Missing
        {
            result = result.multiplied(.scene.nodes[.models[model].node].localTransform())
            model  = .models[model].parent
        }

        return .space.isIdentity() ? result : result.multiplied(.scene.nodes[0].localTransform())
    }

    // Gives area light `light` its size: one unit of the file, as large as `world` makes it. The file
    // states a brightness and no luminance, so the light keeps the intensity a point light would have
    // in front of it, whatever its size.
    private mtd const sizeLight(light: *Light, world: Matrix4x4)
    {
        // The face lies along X and Z, and shines down Y.
        let x = world.transformDirection(Vector3.UnitX).length()
        let y = world.transformDirection(Vector3.UnitY).length()
        let z = world.transformDirection(Vector3.UnitZ).length()
        if light.kind == .Rect
        {
            light.width     = x
            light.height    = z
            light.intensity *= light.luminancePerCandela()
            return
        }

        light.radius = (x + y + z) / 6
    }

    // Converts the camera that `reader` reads, without its name.
    mtd const cameraOf(reader: PropertyReader)->Camera
    {
        func number(reader: PropertyReader, name: string, fallback: f64)->f32 => cast(f32, reader.real(name, fallback))

        let width     = number(reader, "AspectWidth", 0)
        let height    = number(reader, "AspectHeight", 0)
        let ratio     = width > 0 and height > 0 ? width / height : 0_f32
        let nearPlane = number(reader, "NearPlane", 10) * .space.meters
        let farPlane  = number(reader, "FarPlane", 4000) * .space.meters
        var result    = Camera{aspect: ratio}
        result.nearPlane = nearPlane > 0 ? nearPlane : result.nearPlane
        result.farPlane  = farPlane > result.nearPlane ? farPlane : 0
        if reader.integer("CameraProjectionType", 0) == 1
        {
            // A zoom of one is thirty units wide, except in the files of Blender, which writes meters.
            const UnitsPerZoom = 30_f32
            let unit = reader.graph.document.isFromBlender() ? 1 : UnitsPerZoom * .space.meters
            let half = Math.max(number(reader, "OrthoZoom", 1) * unit / 2, 1e-4)
            result.kind     = .Orthographic
            result.xMagnify = half
            result.yMagnify = half / (ratio > 0 ? ratio : 1)
            result.farPlane = Math.max(farPlane, result.nearPlane * 2)
            return result
        }

        // The film moves by inches, and shows more of its side.
        const FilmWidth  = 0.816_f32
        const FilmHeight = 0.612_f32
        let filmWidth  = number(reader, "FilmWidth", FilmWidth)
        let filmHeight = number(reader, "FilmHeight", FilmHeight)
        if filmWidth > 0 and filmHeight > 0
        {
            result.xShift = number(reader, "FilmOffsetX", 0) / (filmWidth / 2)
            result.yShift = number(reader, "FilmOffsetY", 0) / (filmHeight / 2)
        }

        // The aperture mode says which of the redundant angles is the authored one.
        let half = func(degrees: f32)->f32 => Math.tan(Math.toRadians(Math.clamp(degrees, 0.01, 179)) / 2)
        var slope: f32     // Half the height of the view at a distance of one.
        var mode = reader.integer("ApertureMode", 2)
        if reader.isAnimated("FocalLength")
        {
            // Applications animate the length and leave the mode alone.
            mode = 3
        }

        switch mode
        {
        case 0:
            slope = half(number(reader, "FieldOfViewY", 40))

        case 1:
            slope = half(number(reader, "FieldOfView", 40)) / (ratio > 0 ? ratio : 1)

        case 3:
            const MillimetersPerInch = 25.4_f32
            let film  = filmHeight * MillimetersPerInch
            let focal = number(reader, "FocalLength", 35)
            slope = film > 0 and focal > 0 ? film / 2 / focal : 0

        default:
            slope = half(number(reader, "FieldOfView", 40))
        }

        if slope > 0
        {
            result.verticalFov = Angle.fromRadians(2 * Math.atan(slope))
        }

        return result
    }

    // Converts the light that `reader` reads, without its name nor the size of an area light.
    mtd const lightOf(reader: PropertyReader)->Light
    {
        const Kinds  = [LightKind.Point, LightKind.Directional, LightKind.Spot, LightKind.Rect]
        const Sphere = 1
        var kind = Kinds[cast(u64, Math.clamp(reader.integer(LightTypeProperty, 0), 0, AreaLight))]
        if kind == .Rect and reader.integer("AreaLightShape", 0) == Sphere
        {
            kind = .Point
        }

        with var result: #returntype
        {
            .kind      = kind
            .color     = reader.color("Color", {1, 1, 1})
            .intensity = cast(f32, Math.max(reader.real("Intensity", 100), 0) / 100)
        }

        if reader.real("CastLight", 1) < 0.5
        {
            result.intensity = 0
        }

        if reader.integer("EnableFarAttenuation", 0)
        {
            result.range = Math.max(cast(f32, reader.real("FarAttenuationEnd", 0)) * .space.meters, 0)
        }

        // The file states full cone angles, and Prism angles from the axis.
        if result.kind == .Spot
        {
            let isNamed = reader.graph.document.isNamed()
            let outer   = Math.clamp(cast(f32, reader.real(isNamed ? "Cone angle" : "OuterAngle", 45)), 0.01, 179)
            let inner   = Math.clamp(cast(f32, reader.real(isNamed ? "HotSpot" : "InnerAngle", 0)), 0, outer)
            result.outerConeAngle = Angle.fromDegrees(outer / 2)
            result.innerConeAngle = Angle.fromDegrees(inner / 2)
        }

        return result
    }
}

private impl MeshBudget
{
    mtd const covers(used: MeshBudget)->bool
        => used.vertices <= .vertices and used.indices <= .indices and used.offsets <= .offsets

    mtd take(used: MeshBudget)
    {
        .vertices -= used.vertices
        .indices  -= used.indices
        .offsets  -= used.offsets
    }
}

private impl MeshShape
{
    // Reads and builds the shape within `budget`, which it does not change.
    mtd readAndBuild(graph: *const ObjectGraph, options: ImportOptions, budget: MeshBudget) fail
    {
        .source   = try GeometrySource.read(graph, .geometry, options)
        .tangents = .tangents and graph.member(.geometry, "LayerElementTangent") != Missing
        var left = budget
        try .build(graph, ref left)

        // Only what materials and `shapeOf` may still ask stays until the mesh joins the scene.
        .source.trim()
        .used = {budget.vertices - left.vertices, budget.indices - left.indices, budget.offsets - left.offsets}
    }

    // Builds the parts of the geometry read, with their skin and their morph targets.
    mtd build(graph: *const ObjectGraph, budget: *MeshBudget) fail
    {
        let object = .geometry
        if .tangents
        {
            try .source.readTangents(graph.document, graph.objects[object].element)
        }

        .issue = {}
        .parts = try .source.build(cast(u32, .materials.count), ref .slots, budget, ref .issue)

        // Skins and shapes move the control points of a surface, not those of its polygons.
        if .parts.isEmpty() or graph.classOf(object) == "NurbsSurface"
        {
            return
        }

        // Deform the parts, whose vertices still name their control points.
        let weights = try PointWeights.read(graph, object, .source.points.count)
        if not weights.clusters.isEmpty()
        {
            for ref part in .parts
            {
                .ownJoint = weights.apply(part) or .ownJoint
            }

            .clusters = weights.clusters
        }

        let targets = try ShapeTarget.readAll(graph, object)
        if targets.isEmpty()
        {
            return
        }

        var offsetSlots: Array!{u32}
        offsetSlots.resize(.source.points.count)
        for target in targets
        {
            try checkImportCancellation("FBX")
            try target.apply(graph, .parts.toSlice(), offsetSlots.toSlice(), budget)
            .weights.add(target.weightAt(ShapeTarget.restPercent(graph, target.channel)))
        }

        .targets = targets
    }
}
