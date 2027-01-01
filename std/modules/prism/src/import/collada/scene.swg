#global namespace Collada

using Core, Core.Math, Swag, Usd

// Joints over all skins, one bind matrix each.
private const MinSkinJoints = 1024 * 1024_u64
private func maxSkinJoints()->u64 => hostLimit(MinSkinJoints, 128)

// Nodes that instances add, each of which copies a whole subtree of the document.
private const MinInstancedNodes = 1024 * 1024_u64
private func maxInstancedNodes()->u64 => hostLimit(MinInstancedNodes, 1024)

private const ExternalReference = "COLLADA references to other files"

// A `node` element still to become a scene node.
private struct PendingNode
{
    element:     u32
    parent:      u32      // Scene node, or `NoElement`.
    depth:       u32
    isInstanced: bool     // Reached through an `instance_node`, its own or that of an ancestor.
}

// What materials need to know of a geometry, before its primitives are built.
private struct GeometryHeader
{
    symbols: Array!{string}     // Material symbol of each part.
    sets:    Array!{u32}        // Number of each texture coordinate set.
}

// A scene mesh made from a geometry or a controller, for one list of materials.
private struct BuiltMesh
{
    materials:   Array!{u32}
    mesh:        u32
    skin:        u32 = NoElement     // Index in `SceneBuilder.skins`.
    morph:       u32 = NoElement     // `source` element of the morph weights.
    targetCount: u64
}

// The joints of a mesh, and whether some of its weights follow the node that places it.
private struct BuiltSkin
{
    binding:  SkinBinding
    ownJoint: bool
}

// A skinned mesh placed by a node, whose joints have no scene node yet.
private struct SkinPlacement
{
    node:      u32             // Scene node.
    skin:      u32             // Index in `SceneBuilder.skins`.
    skeletons: Array!{u32}     // `node` elements to look for the joints under.
}

// A mesh with morph targets placed by a node.
struct MorphPlacement
{
    node:    u32     // Scene node.
    weights: u32     // `source` element, or `NoElement`.
    count:   u64
}

// Builds a scene from the elements of a document.
struct SceneBuilder
{
    document:  *const Document
    options:   ImportOptions
    scene:     *Scene
    space:     DocumentSpace
    budget:    *Budget
    geometry:  GeometryReader
    materials: MaterialLibrary
    visual:    u32 = NoElement                  // `visual_scene` element shown.
    animated:  HashTable!{u32, bool}            // Elements an animation changes, see `AnimationSet`.
    placed:    HashTable!{u32, Array!{u32}}     // Scene nodes, cameras or lights that each element became.
    morphs:    Array!{MorphPlacement}

    private
    {
        headers:    HashTable!{u32, GeometryHeader}
        instanced:  u64                 // Nodes queued through an instance.
        loaded:     Geometry            // Last geometry read.
        loadedFrom: u32 = NoElement     // Its element, or `NoElement` once its parts are taken.
        meshes:     HashTable!{u32, Array!{BuiltMesh}}     // Meshes made from each source element.
        skins:      Array!{BuiltSkin}
        placements: Array!{SkinPlacement}
    }
}

impl SceneBuilder
{
    mtd run() fail
        where ends any Scene.nodes
        where ends any Scene.roots
    {
        let document = .document
        let shown    = document.child(document.child(document.root(), "scene"), "instance_visual_scene")
        .visual = shown == NoElement ? NoElement : document.target(shown, "url", "visual_scene")
        if .visual == NoElement
        {
            .visual = document.child(document.child(document.root(), "library_visual_scenes"), "visual_scene")
        }

        var root = NoElement
        if not .space.isIdentity()
        {
            root = try .addNode({rotation: .space.rotation, scale: {.space.meters, .space.meters, .space.meters}}, NoElement)
        }

        if .visual == NoElement
        {
            try .placeLibrary(root)
            return
        }

        try .addHierarchy(root)
        try .addSkins()
    }

    // Shows every geometry of a document that has no scene.
    private mtd placeLibrary(root: u32) fail
    {
        let document = .document
        for library in document.children(document.root(), "library_geometries")
        {
            for element in document.children(library, "geometry")
            {
                let node = try .addNode({name: document.label(element)}, root)
                try .placeMesh(node, NoElement, element)
            }
        }
    }

    private mtd const nodeLimitError()->Errors.OverflowError
        => limitError("COLLADA scene exceeds the limit of % nodes", .options.maxNodes)

    private mtd addNode(node: #move Node, parent: u32)->u32 fail
    {
        if .scene.nodes.count >= .options.maxNodes
        {
            fail .nodeLimitError()
        }

        let index = cast(u32, .scene.nodes.count)
        .scene.nodes.add(#move node)
        if parent == NoElement
        {
            .scene.roots.add(index)
        }
        else
        {
            .scene.nodes[parent].children.add(index)
        }

        return index
    }

    // Adds the nodes of the visual scene, parents before children. An instance of a node adds a copy
    // of all that is under it, so a node that instantiates itself or one above it never ends.
    private mtd addHierarchy(root: u32) fail
    {
        var pending: Array!{PendingNode}
        var path:    Array!{u32}       // Elements of the current node and of those above it.
        var onPath:  HashSet!{u32}     // The same, to find one.
        try .queueChildren({.visual, root, 0, false}, root, 0, ref pending)
        while not pending.isEmpty()
        {
            try checkImportCancellation("COLLADA")
            let entry = pending.popBack()

            // The queue is read from its end, so the path to an entry is the start of the last one.
            while path.count > entry.depth
            {
                onPath.remove(path.popBack())
            }

            if onPath.contains(entry.element)
            {
                fail invalidError("COLLADA node \"%\" instantiates itself", shown(.document.label(entry.element)))
            }

            path.add(entry.element)
            onPath.add(entry.element)
            if entry.depth >= MaxHierarchyDepth
            {
                fail nodeDepthError()
            }

            let index = try .addNode(try .nodeOf(entry.element), entry.parent)
            .place(entry.element, index)
            try .queueChildren(entry, index, entry.depth + 1, ref pending)
            try .addContents(entry.element, index)
        }
    }

    // Queues the nodes under the element of `entry`, or under the visual scene, as children of the
    // scene node `parent`. The last one goes first since the queue is read from its end.
    private mtd queueChildren(entry: PendingNode, parent, depth: u32, pending: *Array!{PendingNode}) fail
    {
        let document = .document
        for child in reversed(document.children(entry.element).toSlice())
        {
            var next = PendingNode{child, parent, depth, entry.isInstanced}
            switch document.name(child)
            {
            case "node":
                break

            case "instance_node":
                next.element     = document.target(child, "url", "node")
                next.isInstanced = true
                if next.element == NoElement
                {
                    .noteMissing(document.attribute(child, "url"))
                    continue
                }

            default:
                continue
            }

            // Every queued entry becomes a scene node: refuse it before it takes memory.
            if .scene.nodes.count + pending.count >= .options.maxNodes
            {
                fail .nodeLimitError()
            }

            if next.isInstanced
            {
                if .instanced >= maxInstancedNodes()
                {
                    fail limitError("COLLADA instances exceed the limit of % nodes", maxInstancedNodes())
                }

                .instanced += 1
            }

            pending.add(next)
        }
    }

    // Remembers that scene object `index` comes from `element`.
    private mtd place(element, index: u32)
    {
        if not .placed.contains(element)
        {
            .placed.add(element, {})
        }

        .placed[element].add(index)
    }

    private mtd noteMissing(url: string)
    {
        if url.count and not Utf8.startsWith(url, "#")
        {
            .scene.noteIgnored(ExternalReference)
        }
        else if url.count
        {
            .scene.noteIgnored(Format.toString("COLLADA instance of '%' that the document does not define", url))
        }
    }

    private mtd const nodeOf(element: u32)->Node fail
    {
        let document  = .document
        var result    = Node{name: document.label(element)}
        let transform = try transformOf(document, element)
        let split     = transform.decomposed()
        if split.isExact or .animated.contains(element)
        {
            result.translation = split.placement.translationVector()
            result.rotation    = split.placement.rotation.toQuaternion()
            result.scale       = split.placement.scaleVector()
        }
        else
        {
            result.matrix    = transform.toMatrix4x4()
            result.hasMatrix = true
        }

        for extra in document.children(element, "extra")
        {
            for technique in document.children(extra, "technique")
            {
                let visibility = document.child(technique, "visibility")
                if visibility != NoElement
                {
                    let shown = document.content(visibility)
                    result.visible = shown != "0" and shown != "false"
                }
            }
        }

        return result
    }

    // Places the meshes, the lights and the cameras of the node `element` on scene node `index`.
    private mtd addContents(element, index: u32) fail
    {
        let document = .document
        for child in document.children(element)
        {
            let name = document.name(child)
            if name != "instance_geometry" and
               name != "instance_controller" and
               name != "instance_camera" and
               name != "instance_light"
            {
                continue
            }

            let url    = document.attribute(child, "url")
            let target = document.target(child, "url", name["instance_".count to])
            if target == NoElement
            {
                .noteMissing(url)
                continue
            }

            switch name
            {
            case "instance_light":
                var light: Light
                if not (try readLight(document, target, .space.meters, ref light))
                {
                    .scene.noteIgnored("COLLADA ambient light")
                    continue
                }

                light.name = document.label(target)
                var node = index
                if .scene.nodes[node].light != NoLight
                {
                    node = try .addNode({name: document.label(target)}, index)
                }

                let number = cast(u32, .scene.lights.count)
                .scene.lights.add(#move light)
                .scene.nodes[node].light = number
                .place(target, number)

            case "instance_camera":
                var node = index
                if .scene.nodes[node].camera != NoCamera
                {
                    node = try .addNode({name: document.label(target)}, index)
                }

                let number = cast(u32, .scene.cameras.count)
                .scene.cameras.add(try cameraOf(document, target, .space.meters))
                .scene.cameras.backPtr().name = document.label(target)
                .scene.nodes[node].camera     = number
                .place(target, number)

            default:
                try .placeMesh(index, child, target)
            }
        }
    }

    // Places the mesh of the geometry or controller `source` on scene node `index`, with the
    // materials that `instance` binds.
    private mtd placeMesh(index, instance, source: u32) fail
    {
        let document = .document
        let shape    = Deformation.read(document, source)
        if shape.geometry == NoElement
        {
            .scene.noteIgnored(Format.toString("COLLADA controller '%' without a geometry that the document defines", document.label(source)))
            return
        }

        let header    = try .headerOf(shape.geometry)
        let materials = try .bindMaterials(instance, header)
        if not .meshes.contains(source)
        {
            .meshes.add(source, {})
        }

        var built: BuiltMesh
        var isKnown = false
        for known in .meshes[source] where known.materials == materials
        {
            built   = known
            isKnown = true
            break
        }

        if not isKnown
        {
            built = try .buildMesh(shape, materials)
            .meshes[source].add(built)
        }

        if built.mesh == NoMesh
        {
            return
        }

        var node = index
        if .scene.nodes[node].mesh != NoMesh
        {
            node = try .addNode({name: .scene.meshes[built.mesh].name}, index)
        }

        .scene.nodes[node].mesh = built.mesh
        if built.targetCount
        {
            .morphs.add({node, built.morph, built.targetCount})
        }

        if built.skin == NoElement
        {
            return
        }

        var placement = SkinPlacement{node: node, skin: built.skin}
        for skeleton in document.children(instance, "skeleton")
        {
            let root = document.find(document.content(skeleton))
            if root != NoElement and document.name(root) == "node"
            {
                placement.skeletons.add(root)
            }
        }

        .placements.add(#move placement)
    }

    private mtd headerOf(geometry: u32)->GeometryHeader fail
    {
        if let known = .headers.tryFind(geometry)
        {
            return known.value
        }

        .loaded     = try .geometry.read(geometry)
        .loadedFrom = geometry
        var result: #returntype
        for ref part in .loaded.parts
        {
            result.symbols.add(part.symbol)
        }

        result.sets = .loaded.sets
        .headers.add(geometry, result)
        return result
    }

    // Returns the scene material of each part of a geometry.
    private mtd bindMaterials(instance: u32, header: GeometryHeader)->Array!{u32} fail
    {
        let document = .document
        var bound: HashTable!{string, u32}
        let binding  = instance == NoElement ? NoElement : document.child(document.child(instance, "bind_material"), "technique_common")
        for child in document.children(binding, "instance_material")
        {
            let symbol = document.attribute(child, "symbol")
            if not bound.contains(symbol)
            {
                bound.add(symbol, child)
            }
        }

        var result: #returntype
        for part in header.symbols
        {
            // Some files leave the faces without a symbol when a single material is bound.
            let isAlone  = not part.count and bound.count == 1 and header.symbols.count == 1
            let symbol   = isAlone ? document.attribute(document.child(binding, "instance_material"), "symbol") : part
            var material = NoElement
            var bindings: Array!{TexCoordBinding}
            if let known = bound.tryFind(symbol)
            {
                material = document.target(known.value, "target", "material")
                if material == NoElement
                {
                    .scene.noteIgnored(Format.toString("COLLADA material '%' that the document does not define",
                                                       document.attribute(known.value, "target")))
                }

                for input in document.children(known.value, "bind_vertex_input") where document.attribute(input, "input_semantic") == "TEXCOORD"
                {
                    bindings.add({document.attribute(input, "semantic"), try document.count(input, "input_set", 0)})
                }
            }

            // Some files bind nothing, and name the material itself.
            if material == NoElement and symbol.count
            {
                let named = document.find(symbol)
                material = named != NoElement and document.name(named) == "material" ? named : NoElement
            }

            result.add(material == NoElement ? NoMaterial : try .materials.resolve(material, bindings.toSlice(), header.sets.toSlice()))
        }

        return result
    }

    private mtd buildMesh(shape: Deformation, materials: Array!{u32})->BuiltMesh fail
    {
        let document = .document
        var result   = BuiltMesh{materials: materials, mesh: NoMesh}
        if .loadedFrom != shape.geometry
        {
            .loaded = try .geometry.read(shape.geometry)
        }

        // The parts move to the scene: another list of materials reads the geometry again.
        .loadedFrom = NoElement
        var geometry = #move .loaded
        if geometry.parts.isEmpty()
        {
            return result
        }

        if shape.morph != NoElement
        {
            let morph = try MorphBinding.read(document, shape.morph)
            for target in morph.targets
            {
                try .addTarget(ref geometry, target, morph.isRelative)
            }

            result.morph       = morph.weights
            result.targetCount = morph.targets.count
        }

        if shape.skin != NoElement
        {
            var skin = BuiltSkin{binding: try SkinBinding.read(document, shape.skin, geometry.positionCount)}
            if not skin.binding.weights.influences.isEmpty()
            {
                let ownJoint = cast(u32, skin.binding.names.count)
                skin.ownJoint = skin.binding.usesBind
                for ref part in geometry.parts where part.marks.indices.isEmpty()
                {
                    skin.ownJoint = skin.binding.weights.apply(ref part.primitive, part.origins.toSlice(), ownJoint) or skin.ownJoint
                }

                skin.binding.weights = {}
                result.skin = cast(u32, .skins.count)
                .skins.add(#move skin)
            }
        }

        var mesh: Mesh
        mesh.name = geometry.name
        for ref part, index in geometry.parts
        {
            if part.marks.indices.isEmpty()
            {
                part.primitive.material = materials[index]
                mesh.primitives.add(#move part.primitive)
            }
            else
            {
                part.marks.material = materials[index]
                mesh.marks.add(#move part.marks)
            }
        }

        if result.targetCount
        {
            mesh.weights = try MorphBinding.weightsOf(document, result.morph, result.targetCount)
        }

        result.mesh = cast(u32, .scene.meshes.count)
        .scene.meshes.add(#move mesh)
        return result
    }

    // Adds the shape of the geometry `element` as a morph target of every part of `base`.
    private mtd addTarget(base: *Geometry, element: u32, isRelative: bool) fail
    {
        try checkImportCancellation("COLLADA")
        let positions = try .geometry.positionsOf(element)
        if positions.count < base.positionCount
        {
            fail invalidError("COLLADA morph target \"%\" has % positions for %", shown(.document.label(element)), positions.count, base.positionCount)
        }

        // The normals of a target follow its own polygons. They match those of the mesh when both
        // list the same corners, as every exporter writes them.
        let saved  = deref .budget
        let target = try .geometry.read(element)
        deref .budget = saved
        for ref part, index in base.parts where part.marks.indices.isEmpty()
        {
            let count = part.origins.count
            if count > .budget.offsets
            {
                fail limitError("COLLADA scene exceeds the limit on morph target offsets")
            }

            .budget.offsets -= count
            var shape: MorphTarget
            shape.positions.reserve(count)
            for point, vertex in part.origins
            {
                shape.positions.add(isRelative ? positions[point] : positions[point] - part.primitive.positions[vertex])
            }

            if index < target.parts.count and
               target.parts[index].origins == part.origins and
               target.parts[index].primitive.normals.count == part.primitive.normals.count
            {
                for normal, vertex in target.parts[index].primitive.normals
                {
                    shape.normals.add(isRelative ? normal : normal - part.primitive.normals[vertex])
                }
            }

            part.primitive.targets.add(#move shape)
        }
    }

    // Adds one skin per node placing a skinned mesh, once every joint has its node.
    private mtd addSkins() fail
    {
        var finder    = JointFinder{document: .document}
        var remaining = maxSkinJoints()
        for placement in .placements
        {
            let built = ref .skins[placement.skin]
            let count = built.binding.names.count + (built.ownJoint ? 1 : 0)
            if count > remaining
            {
                fail limitError("COLLADA scene exceeds the limit of % skin joints", maxSkinJoints())
            }

            remaining -= count
            var skin: Skin
            skin.name = .scene.meshes[.scene.nodes[placement.node].mesh].name
            for name, index in built.binding.names
            {
                let element = finder.find(name, built.binding.isById, placement.skeletons.toSlice(), .visual)
                let known   = element == NoElement ? null : .placed.tryFind(element)
                if known
                {
                    skin.joints.add(known.value[0])
                    skin.inverseBindMatrices.add(built.binding.matrices[index])
                    continue
                }

                // What a joint outside the scene moves stays with the mesh.
                skin.joints.add(placement.node)
                skin.inverseBindMatrices.add(built.binding.bindShape)
            }

            if built.ownJoint
            {
                skin.joints.add(placement.node)
                skin.inverseBindMatrices.add(built.binding.bindShape)
            }

            .scene.nodes[placement.node].skin = cast(u32, .scene.skins.count)
            .scene.skins.add(#move skin)
        }
    }
}
