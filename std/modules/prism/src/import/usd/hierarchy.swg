#global namespace Usd

using Core, Core.Math

// Nesting of the prims a scene is built from, through instances of instances.
private const MaxDepth = 512_u64

// Prims visited per node that the scene may hold: nested instances of empty prims add no node.
private const VisitsPerNode = 64_u64

private const CancellationVisit = 4096_u64

// Builds the nodes of a scene, and what they place, from the prims of a composed stage.
struct SceneReader
{
    builder:                  *SceneBuilder
    materials:                MaterialReader
    cutter:                   PolygonCutter
    private animation:        Animation
    private channels:         HashTable!{u32, Array!{AnimationChannel}}     // Transform channels of each animated prim, for its next instances.
    private visibilities:     HashTable!{u32, u32}        // Sampler of each prim that shows and hides, for its next instances.
    domes:                    Array!{Dome}                // Dome lights found so far.
    private meshes:           HashTable!{String, u32}     // Meshes built so far, by `meshKey`.
    pointChannels:            HashTable!{u32, u32}        // Sampler of the target weights of each mesh with animated points.
    private displayMaterials: HashTable!{u32, u32}        // Materials of the gprims without one, by their traits.
    private unitNode:         u32 = NoNode                // Node that converts the units and the axes of the stage, or `NoNode`.
    private visits:           u64
    private depth:            u64     // Prims being visited, one inside the other.
    stageCorners:             u64     // Face corners of the subdivided meshes of the stage, once counted.
    stageCurvePoints:         u64     // Points of the curves of the stage, once counted.
    instanceCount:            u64     // Mesh instances placed so far, held under `ImportOptions.maxInstances`.
}

// What a prim takes from its ancestors.
private struct Surroundings
{
    parent:    u32    = NoNode     // Node of the closest ancestor, `NoNode` for a root of the scene.
    world:     Affine              // Transform of that node to world space.
    unit:      Affine              // Transform of the root of the stage to world space.
    isVisible: bool   = true       // Whether the prim and its ancestors are shown at the first second.
    blinks:    bool                // Whether an ancestor shows and hides over time.
    purpose:   string = "default"
}

impl SceneReader
{
    func create(builder: *SceneBuilder)->SceneReader
    {
        return {builder: builder, materials: MaterialReader.create(builder)}
    }

    // Builds the whole scene. A stage in centimeters with Z up gets a root node that brings it to
    // meters with Y up.
    mtd run() fail
    {
        let builder = .builder
        let stage   = builder.stage
        var unit: Placement
        let upAxis  = stage.field("upAxis")
        if upAxis != null and upAxis.text() == "Z"
        {
            unit.rotation = Rotation.ofAxis(0, -90)
        }

        let metersPerUnit = builder.metersPerUnit
        unit.scale = [metersPerUnit, metersPerUnit, metersPerUnit]
        let world = Affine.ofPlacement(unit)
        if metersPerUnit != 1 or unit.rotation.x != 0
        {
            .unitNode = try .addNode("Stage", NoPrim)
            builder.scene.roots.add(.unitNode)
            builder.scene.nodes[.unitNode].rotation = unit.rotation.toQuaternion()
            builder.scene.nodes[.unitNode].scale    = unit.scaleVector()
        }

        builder.primStack.add(0)
        for prim in builder.childrenOf(0)
        {
            try .visit(prim, {parent: .unitNode, world: world, unit: world})
        }

        builder.primStack.clear()
        try .lightEnvironment()
        if not .animation.channels.isEmpty()
        {
            builder.scene.animations.add(#move .animation)
        }
    }

    // Builds the node of `prim`, what it places, and its descendants.
    private mtd visit(prim: u32, around: Surroundings) fail
    {
        let builder = .builder
        let element = ref builder.stage.prims[prim]
        if element.specifier != .Def or not isActive(element) or isAbstractType(element.typeName)
        {
            return
        }

        try .enter(prim)
        defer .leave()
        builder.primStack.add(prim)
        defer builder.primStack.removeBack()
        let index  = try .addNode(builder.nameOf(prim), prim)
        var inside = around
        inside.parent = index

        // Place the node. One that resets the stack hangs from the root of the stage.
        var parent = around.parent
        if isTransformable(element.typeName)
        {
            let transform = LocalTransform.read(element)
            if transform.resetsStack
            {
                parent       = .unitNode
                inside.world = around.unit
            }

            inside.world = (try .placeNode(index, prim, transform)).multiplied(inside.world)
        }

        // A node hides its subtree, except for a prim that it does not hold: one that resets the
        // stack takes the state of its ancestors.
        let isApart   = parent != around.parent
        let isVisible = element.tokenAt("visibility", builder.timeStart, "inherited") != "invisible"
        inside.isVisible = around.isVisible and isVisible
        inside.purpose   = element.tokenAt("purpose", builder.timeStart, around.purpose)
        builder.scene.nodes[index].visible = isVisible and (around.isVisible or not isApart)
        if isApart and around.blinks
        {
            builder.ignore("UsdGeomImageable.visibility.timeSamples above a prim that resets its transform")
        }

        let blinks = isBlinking(element)
        inside.blinks = around.blinks or blinks

        // Guides and proxies stand for the geometry that is drawn.
        let isDrawn = inside.purpose != "guide" and inside.purpose != "proxy"
        if isDrawn
        {
            try .placeContent(index, prim, inside)
        }

        if element.typeName != "PointInstancer"
        {
            for child in builder.childrenOf(prim)
            {
                try .visit(child, inside)
            }
        }

        // A grouping prim with nothing to show for it, such as the scope of the materials, is not
        // worth a node.
        let isEmpty = index == builder.scene.nodes.count - 1 and builder.scene.nodes[index].mesh == NoMesh
        if isEmpty and not isTransformable(element.typeName)
        {
            builder.scene.nodes.removeBack()
            builder.nodePrims.removeBack()
            if builder.primNodes[prim] == index
            {
                builder.primNodes[prim] = NoNode
            }

            return
        }

        if blinks
        {
            .animateVisibility(index, prim)
        }

        if parent == NoNode
        {
            builder.scene.roots.add(index)
        }
        else
        {
            builder.scene.nodes[parent].children.add(index)
        }
    }

    // Starts the visit of `prim`, to end with `leave`. Bounds the work of a stage whose instances
    // hold each other, and answers cancellations.
    mtd enter(prim: u32) fail
    {
        let builder = .builder
        .visits += 1
        if .depth >= MaxDepth or .visits / VisitsPerNode > builder.options.maxNodes
        {
            fail limitError("USD prim % nests or repeats too many instances", builder.stage.pathOf(prim))
        }

        if .visits % CancellationVisit == 0
        {
            try checkImportCancellation("USD")
        }

        .depth += 1
    }

    mtd leave() { .depth -= 1 }

    // Gives node `index` the mesh, light, camera or instances of `prim`.
    private mtd placeContent(index, prim: u32, inside: Surroundings) fail
    {
        let builder  = .builder
        let typeName = builder.stage.prims[prim].typeName.toString()
        switch typeName
        {
        case "PointInstancer":
            try .placeInstances(index, prim)

        case "DomeLight", "DomeLight_1":
            .reportDome(prim, inside)
            reportLightInputs(builder, prim)
            if inside.isVisible
            {
                .addDome(prim, inside.world)
            }

        case "Camera":
            builder.scene.nodes[index].camera = cast(u32, builder.scene.cameras.count)
            builder.scene.cameras.add(readCamera(builder, prim, inside.world))
            try builder.animateCamera(prim, inside.world)

        case "DistantLight", "SphereLight", "RectLight", "DiskLight", "CylinderLight":
            builder.scene.nodes[index].light = cast(u32, builder.scene.lights.count)
            builder.scene.lights.add(readLight(builder, prim, inside.world))
            reportLightInputs(builder, prim)
            try builder.animateLight(prim, inside.world)

        default:
            if isDrawable(typeName)
            {
                .placeMesh(index, try .meshOf(prim))
            }
            else if let feature = ignoredSchema(typeName)
            {
                builder.ignore(feature)
            }
        }
    }

    // Adds a node named `name` for `prim`, linked to no parent.
    mtd addNode(name: string, prim: u32)->u32 fail
        where ends any SceneBuilder.nodePrims
        where ends any SceneBuilder.scene.nodes
    {
        let builder = .builder
        if builder.scene.nodes.count >= builder.options.maxNodes
        {
            fail limitError("USD scene exceeds the limit of % nodes", builder.options.maxNodes)
        }

        let index = cast(u32, builder.scene.nodes.count)
        builder.scene.nodes.add(Node{name: name})
        builder.nodePrims.add(prim)
        if prim != NoPrim and builder.primNodes[prim] == NoNode
        {
            builder.primNodes[prim] = index
        }

        return index
    }

    // Gives node `index` the transform of `prim` and its animation. Returns the transform at the
    // first second.
    mtd placeNode(index, prim: u32, transform: LocalTransform)->Affine fail
        where ends .animation.channels
        where ends .animation.samplers
    {
        let builder = .builder
        if transform.isIdentity()
        {
            return Affine.Identity
        }

        let matrix = transform.matrixAt(builder.timeStart)
        if not matrix.isFinite()
        {
            fail invalidError("USD prim % has a transform that is not finite", builder.stage.pathOf(prim))
        }

        // Channels drive a translation, a rotation and a scale only: an animated shear is lost.
        let split      = transform.placementAt(builder.timeStart)
        let isAnimated = transform.isAnimated()
        with let node  = ref builder.scene.nodes[index]
        {
            .translation = split.placement.translationVector()
            .rotation    = split.placement.rotation.toQuaternion()
            .scale       = split.placement.scaleVector()
            if not split.isExact and not isAnimated
            {
                .matrix    = matrix.toMatrix4x4()
                .hasMatrix = true
            }
        }

        if isAnimated
        {
            try .animateNode(index, prim, transform)
        }

        return matrix
    }

    // Names as ignored the animation of the dome light `prim`, which the still environment of the scene
    // cannot follow: that of its properties, of its place or of its visibility.
    private mtd reportDome(prim: u32, inside: Surroundings)
    {
        let builder    = .builder
        var isAnimated = inside.blinks
        for ref property in builder.stage.prims[prim].properties where property.name != "visibility" and property.varies()
        {
            isAnimated = true
        }

        for ancestor in builder.primStack
        {
            for ref property in builder.stage.prims[ancestor].properties where Utf8.startsWith(property.name, "xformOp:") and property.varies()
            {
                isAnimated = true
            }
        }

        if isAnimated
        {
            builder.ignore("UsdLuxDomeLight.timeSamples")
        }
    }

    // Drives the property `path` of node `node` with the keyframes `sampler`.
    mtd addTrack(node: u32, path: AnimationPath, sampler: *AnimationSampler)
        where ends .animation.channels
        where ends .animation.samplers
    {
        .animation.channels.add({node, path, cast(u32, .animation.samplers.count)})
        .animation.samplers.add(#move deref sampler)
    }

    // Adds the channel that shows and hides node `index` as `prim` does.
    private mtd animateVisibility(index, prim: u32)
    {
        if let known = .visibilities.tryFind(prim)
        {
            .animation.channels.add({index, AnimationPath.Visibility, known.value})
            return
        }

        let builder  = .builder
        let property = unwrap builder.stage.prims[prim].property("visibility")
        var sampler  = AnimationSampler{components: 1, interpolation: .Step}
        for sample in property.sampleCount()
        {
            let time = builder.seconds(property.samples.times[sample])
            if Math.isFinite(time) and (sampler.times.isEmpty() or time > sampler.times.back())
            {
                sampler.times.add(time)
                sampler.values.add(isShowing(ref property.samples.values[sample]) ? 1 : 0)
            }
        }

        if sampler.times.isEmpty()
        {
            return
        }

        let result = cast(u32, .animation.samplers.count)
        .animation.samplers.add(#move sampler)
        .animation.channels.add({index, AnimationPath.Visibility, result})
        .visibilities.add(prim, result)
    }

    // Adds the channels of the transform of `prim` for node `index`. The nodes of its instances
    // share the keyframes.
    private mtd animateNode(index, prim: u32, transform: LocalTransform) fail
    {
        if let known = .channels.tryFind(prim)
        {
            for channel in known.value
            {
                .animation.channels.add({index, channel.path, channel.sampler})
            }

            return
        }

        var keys = try transform.keys(.builder)
        var added: Array!{AnimationChannel}

        func add(reader: *SceneReader, added: *Array!{AnimationChannel}, node: u32, path: AnimationPath, sampler: *AnimationSampler)
        {
            if not sampler.times.isEmpty()
            {
                added.add({node, path, cast(u32, reader.animation.samplers.count)})
                reader.animation.samplers.add(#move deref sampler)
            }
        }

        add(me, ref added, index, .Translation, ref keys.translation)
        add(me, ref added, index, .Rotation, ref keys.rotation)
        add(me, ref added, index, .Scale, ref keys.scale)
        .animation.channels.add(added.toSlice())
        .channels.add(prim, #move added)
    }

    // Gives `mesh` to node `index`, with the animation of its points.
    mtd placeMesh(index, mesh: u32)
        where ends .animation.channels
    {
        let node = ref .builder.scene.nodes[index]
        node.mesh = mesh
        if let sampler = .pointChannels.tryFind(mesh)
        {
            let clip = ref .animation.samplers[sampler.value]
            node.weights.resize(clip.components)
            sampleValues(clip, 0, node.weights.toSlice())
            .animation.channels.add(AnimationChannel{index, .Weights, sampler.value})
        }
    }

    // Returns the mesh of the gprim `prim`, or `NoMesh` when it draws nothing. The instances of a
    // prototype share it.
    mtd meshOf(prim: u32)->u32 fail
    {
        let builder = .builder
        let source  = .geometrySource(prim)
        let key     = .meshKey(source)
        if let known = .meshes.tryFind(key)
        {
            return known.value
        }

        var primitives: Array!{Primitive}
        var clip:       AnimationSampler
        switch builder.stage.prims[source].typeName.toString()
        {
        case "Mesh", "TetMesh": primitives = try .readMesh(source, ref clip)
        case "NurbsPatch":      primitives = try .readPatch(source, ref clip)
        case "Points":          primitives = try .readPoints(source, ref clip)
        case "BasisCurves", "NurbsCurves", "HermiteCurves": primitives = try .readCurves(source, ref clip)
        default:                primitives = try .readShape(source)
        }

        try .splitTiles(source, ref primitives)
        .reportFrozen(source)
        .reportUnskinned(source, primitives.toSlice())
        .reportUnshaped(source, primitives.toSlice())
        var result = NoMesh
        if not primitives.isEmpty()
        {
            result = cast(u32, builder.scene.meshes.count)
            builder.scene.meshes.add(Mesh{name: builder.nameOf(source), primitives: #move primitives})
            if clip.components
            {
                .pointChannels.add(result, cast(u32, .animation.samplers.count))
                .animation.samplers.add(#move clip)
            }
        }

        .meshes.add(key, result)
        return result
    }

    // Names as ignored the skinning of the gprim `prim` when none of its `primitives` follows it,
    // such as a solid with influences for each vertex: it stays in its rest pose.
    private mtd reportUnskinned(prim: u32, primitives: [..] const Primitive)
    {
        let builder  = .builder
        let typeName = builder.stage.prims[prim].typeName
        if typeName == "Mesh" or typeName == "TetMesh" or primitives.count == 0
        {
            return
        }

        for ref primitive in primitives where not primitive.influences.isEmpty()
        {
            return
        }

        let ancestors = ancestorsOf(builder, prim)
        let around    = ancestors.toSlice()
        if inheritedTarget(builder, around, "skel:skeleton", "Skeleton") != NoPrim and
           inheritedProperty(builder.stage, around, "primvars:skel:jointIndices") != null
        {
            builder.ignore(Format.toString("UsdSkel skinning of UsdGeom%", typeName))
        }
    }

    // Names as ignored the blend shapes of the gprim `prim` when none of its `primitives` has their
    // targets, such as those of a solid, which has no point to move: it stays in its rest shape.
    private mtd reportUnshaped(prim: u32, primitives: [..] const Primitive)
    {
        let element = ref .builder.stage.prims[prim]
        let names   = element.property("skel:blendShapes")
        if names == null or names.value.strings.isEmpty() or primitives.count == 0
        {
            return
        }

        for ref primitive in primitives where not primitive.targets.isEmpty()
        {
            return
        }

        .builder.ignore(Format.toString("UsdSkel blend shapes of UsdGeom%", element.typeName))
    }

    // Names as ignored what changes the shape of the gprim `prim` over time and stays as it starts:
    // the size of a solid, or how the points of a mesh or of curves connect.
    private mtd reportFrozen(prim: u32)
    {
        const Names: [..] const string = ["axis", "basis", "cornerIndices", "cornerSharpnesses", "creaseIndices", "creaseLengths",
                                          "creaseSharpnesses", "curveVertexCounts", "doubleSided", "faceVertexCounts", "faceVertexIndices",
                                          "height", "holeIndices", "knots", "length", "order", "orientation", "pointWeights", "radius",
                                          "radiusBottom", "radiusTop", "size", "surfaceFaceVertexIndices", "tetVertexIndices", "type",
                                          "uKnots", "uOrder", "uVertexCount", "vKnots", "vOrder", "vVertexCount", "width", "wrap"]
        let element = ref .builder.stage.prims[prim]

        // `readFrames` lists the points that move while their faces change.
        if let points = element.property("points") where points.sampleCount() > 1
        {
            return
        }

        for ref property in element.properties where Slice.contains(Names, property.name.toString()) and property.varies()
        {
            .builder.ignore(Format.toString("UsdGeom%.%.timeSamples", element.typeName, property.name))
        }
    }

    // Returns the prim that holds the geometry of the gprim `prim`: its prototype when it is an
    // instance that only places it elsewhere.
    private mtd const geometrySource(prim: u32)->u32
    {
        let stage   = .builder.stage
        let element = ref stage.prims[prim]
        if element.prototype >= stage.prims.count
        {
            return prim
        }

        let prototype = ref stage.prims[element.prototype]
        if prototype.typeName != element.typeName
        {
            return prim
        }

        for ref variant in .builder.variants
        {
            if variant.bindings.contains(prim) or variant.bindings.contains(element.prototype)
            {
                return prim
            }
        }

        for ref property in element.properties where not isPlacing(property.name)
        {
            let other = prototype.property(property.name)
            if other == null or
               property.sampleCount() or
               other.sampleCount() or
               property.value.type != other.value.type or
               not Slice.equals(property.value.bytes.toSlice(), other.value.bytes.toSlice()) or
               .targetsKey(property) != .targetsKey(other) or
               property.value.text() != other.value.text()
            {
                return prim
            }
        }

        return element.prototype
    }

    // Names the mesh of `prim` with what it inherits: two instances of a prototype have different
    // meshes when the prims above them bind other materials or give other primvars.
    private mtd const meshKey(prim: u32)->String
    {
        let builder = .builder
        var result: #returntype = Format.toString("%", prim)
        for ancestor, depth in builder.primStack where depth + 1 < builder.primStack.count
        {
            for ref property in builder.stage.prims[ancestor].properties
            {
                let name = property.name.toString()
                if Utf8.startsWith(name, "material:binding") or Utf8.startsWith(name, "skel:skeleton")
                {
                    result += Format.toString(" %=%", name, .targetsKey(property))
                }
                else if Utf8.startsWith(name, "primvars:")
                {
                    let bytes = property.value.bytes.toSlice()
                    result += Format.toString(" %=%:%", name, bytes.count, Hash.xxHash64(bytes))
                }
            }

            for ref variant, index in builder.variants
            {
                if let changed = variant.bindings.tryFind(ancestor)
                {
                    for ref property in changed.value
                    {
                        result += Format.toString(" %:%=%", index, property.name, .targetsKey(property))
                    }
                }
            }
        }

        // A collection tells two places apart by their paths alone.
        if .bindsByCollection(prim)
        {
            result += .boundByPath(prim)
        }

        return result
    }

    // Reports whether a material collection binding can reach the gprim `prim` where it is placed.
    private mtd const bindsByCollection(prim: u32)->bool
    {
        func binds(builder: *const SceneBuilder, prim: u32)->bool
        {
            if bindsCollection(builder.stage.prims[prim].properties.toSlice())
            {
                return true
            }

            for ref variant in builder.variants
            {
                if let changed = variant.bindings.tryFind(prim) where bindsCollection(changed.value.toSlice())
                {
                    return true
                }
            }

            return false
        }

        for ancestor in .builder.primStack where binds(.builder, ancestor)
        {
            return true
        }

        if binds(.builder, prim)
        {
            return true
        }

        for child in .builder.childrenOf(prim) where binds(.builder, child)
        {
            return true
        }

        return false
    }

    // Writes the materials that the gprim `prim` and its subsets bind where they are placed, in every look.
    private mtd const boundByPath(prim: u32)->String
    {
        let builder = .builder
        var result: #returntype

        func add(result: *String, builder: *const SceneBuilder, prim: u32)
        {
            var binding = MaterialBinding.create(builder, prim)
            deref result += Format.toString(" %:%", prim, binding.find())
            for variant in cast(u32, builder.variants.count)
            {
                binding.variant = variant
                deref result += Format.toString(",%", binding.find())
            }
        }

        add(ref result, builder, prim)
        for child in builder.childrenOf(prim) where builder.stage.prims[child].typeName == "GeomSubset"
        {
            add(ref result, builder, child)
        }

        return result
    }

    // Writes the prims that a relationship targets, by index: the prototypes of instances for
    // paths that go through them.
    private mtd const targetsKey(property: *const Property)->String
    {
        var result: #returntype
        for list in [ref property.targets.explicit, ref property.targets.prepended, ref property.targets.added, ref property.targets.appended]
        {
            for target in deref list
            {
                result += Format.toString("%,", .builder.findPrim(target.toString()))
            }
        }

        return result
    }

    // Fails when the primitive being built for `prim`, with `vertices` and `indices` so far, takes
    // the scene beyond a limit.
    mtd const checkBudget(prim: u32, vertices, indices: u64) fail
    {
        let builder     = .builder
        let maxVertices = builder.options.maxVertices
        let maxIndices  = builder.options.maxIndices
        if vertices > Swag.U32.Max or builder.vertexCount + vertices > maxVertices
        {
            fail limitError("USD scene exceeds the limit of % vertices at %", maxVertices, builder.stage.pathOf(prim))
        }

        if builder.indexCount + indices > maxIndices
        {
            fail limitError("USD scene exceeds the limit of % indices at %", maxIndices, builder.stage.pathOf(prim))
        }
    }

    // Gives `primitive`, a part of the gprim `prim`, its material and the tangents it reads, and
    // counts it.
    mtd finishPrimitive(prim: u32, bound: BoundMaterial, primitive: *Primitive) fail
    {
        let builder = .builder
        primitive.material = bound.material
        if bound.material == NoMaterial
        {
            primitive.material = .displayMaterial(prim, primitive)
        }

        primitive.variants = bound.variants
        for ref mapping in primitive.variants where mapping.material == NoMaterial
        {
            mapping.material = .displayMaterial(prim, primitive)
        }

        // The tangents follow the first look that reads them.
        var reader = primitive.material
        for ref mapping in primitive.variants where not builder.scene.materials[reader].readsTangentFrame()
        {
            reader = mapping.material
        }

        let material = ref builder.scene.materials[reader]
        if material.readsTangentFrame() and primitive.tangents.isEmpty()
        {
            primitive.generateTangents(material.tangentTexCoord())
        }

        try .checkBudget(prim, primitive.positions.count, primitive.indices.count)
        builder.vertexCount += primitive.positions.count
        builder.indexCount  += primitive.indices.count
    }

    // Returns the material of a gprim without one: a matte surface of its display color, gray when
    // it has none.
    private mtd displayMaterial(prim: u32, primitive: *const Primitive)->u32
    {
        let builder     = .builder
        let element     = ref builder.stage.prims[prim]
        let doubleSided = element.numberAt("doubleSided", builder.timeStart, isDoubleSidedByDefault(element.typeName) ? 1 : 0) != 0
        var isBlended: bool
        for color in primitive.colors where color.w < 1
        {
            isBlended = true
            break
        }

        let hasColors = not primitive.colors.isEmpty()
        let key       = (doubleSided ? 1_u32 : 0) | (isBlended ? 2_u32 : 0) | (hasColors ? 4_u32 : 0)
        if let known = .displayMaterials.tryFind(key)
        {
            return known.value
        }

        let result = cast(u32, builder.scene.materials.count)
        with var material: Material
        {
            .name        = "displayColor"
            .metallic    = 0
            .roughness   = 0.5
            .doubleSided = doubleSided
            .alphaMode   = isBlended ? .Blend : .Opaque
            .baseColor   = hasColors ? {1, 1, 1, 1} : {0.5, 0.5, 0.5, 1}
        }

        builder.scene.materials.add(#move material)
        .displayMaterials.add(key, result)
        return result
    }
}

func isActive(prim: *const Prim)->bool
{
    let active = prim.field("active")
    return active == null or active.number(0) != 0
}

// Reports whether a prim type stands for no place in the scene: other prims refer to it.
func isAbstractType(typeName: string)->bool
{
    switch typeName
    {
    case "Material", "Shader", "NodeGraph", "GeomSubset",
         "BlendShape", "SkelAnimation", "LightFilter":
        return true

    case "RenderSettings", "RenderProduct", "RenderVar", "RenderPass", "PhysicsScene", "Backdrop": return true
    }

    return false
}

// Reports whether a prim type has a transform of its own.
func isTransformable(typeName: string)->bool => typeName.count > 0 and typeName != "Scope"

// Reports whether a prim type is geometry the importer reads.
func isDrawable(typeName: string)->bool
{
    switch typeName
    {
    case "Mesh", "Points", "Cube", "Sphere", "Cone", "Plane": return true
    case "BasisCurves", "NurbsCurves", "HermiteCurves":       return true
    case "NurbsPatch", "TetMesh": return true
    case "Cylinder", "Cylinder_1", "Capsule", "Capsule_1":    return true
    }

    return false
}

// Returns the schema of a prim type the importer does not read, or null for one with nothing to
// draw.
func ignoredSchema(typeName: string)->maybe string
{
    switch typeName
    {
    case "", "Xform", "Scope", "SkelRoot", "Skeleton": return null
    case "PortalLight":   return "UsdLuxPortalLight"
    case "GeometryLight": return "UsdLuxGeometryLight"
    case "PluginLight":   return "UsdLuxPluginLight"
    case "Volume":        return "UsdVolVolume"
    }

    return typeName
}

// Reports whether a sample of `visibility` shows its prim; one that is blocked does.
private func isShowing(value: *const Value)->bool => value.text() != "invisible"

// Reports whether `prim` shows and hides over time.
private func isBlinking(prim: *const Prim)->bool
{
    let property = prim.property("visibility")
    if property == null
    {
        return false
    }

    for sample in 1 until Math.max(property.sampleCount(), 1_u64)
    {
        if isShowing(ref property.samples.values[sample]) != isShowing(ref property.samples.values[0])
        {
            return true
        }
    }

    return false
}

// Reports whether a property places or shows a gprim without changing its geometry.
private func isPlacing(name: string)->bool
{
    return Utf8.startsWith(name, "xformOp") or name == "visibility" or name == "purpose"
}
