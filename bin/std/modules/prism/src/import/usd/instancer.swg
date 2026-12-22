#global namespace Usd

using Core, Core.Math

// One instance of a point instancer.
private struct PointInstance
{
    prototype: u32     // Position in the prototypes of the instancer.
    transform: Affine
}

private struct InstanceSet
{
    prototypes: Array!{u32}     // Prims to repeat; `NoPrim` for a path that leads nowhere.
    instances:  Array!{PointInstance}     // The visible instances.
}

// A mesh of a prototype, placed relative to the instance.
//
// A mesh that a skeleton moves is in the space of the skeleton, and keeps it apart from the others.
private struct MeshPlacement
{
    mesh:              u32
    transform:         Affine
    prim:              u32 = NoPrim     // The mesh, when a skeleton or its animation moves it.
    skeleton:          u32 = NoPrim     // That skeleton, if any.
    skeletonTransform: Affine           // Its place relative to the instance.
}

// The placements of one mesh by one point instancer.
private struct MeshInstances
{
    part:       MeshPlacement
    transforms: Array!{Transform3}
    sheared:    Array!{Affine}     // Placements that a translation, a rotation and a scale cannot hold.
}

impl SceneReader
{
    // Gives node `index` the instances of the point instancer `prim`: one list per mesh of its
    // prototypes, held by the node itself when there is only one, else by a child per mesh.
    mtd placeInstances(index, prim: u32) fail
    {
        let builder = .builder
        let set     = try .readInstances(prim)
        var meshes: Array!{MeshInstances}
        var slots:  HashTable!{u32, u64}

        for prototype, slot in set.prototypes
        {
            let parts = try .prototypeMeshes(prim, prototype)
            for part in parts
            {
                let isBound = part.prim != NoPrim
                let list    = isBound ? meshes.count : slots.add(part.mesh, meshes.count, updateValue: false).value
                if list == meshes.count
                {
                    meshes.add(MeshInstances{part: part})
                }

                for instance in set.instances where instance.prototype == slot
                {
                    try .countInstances(prim, 1)
                    let placed = part.transform.multiplied(instance.transform)
                    let split  = placed.decomposed()
                    if not split.isExact
                    {
                        meshes[list].sheared.add(placed)
                        continue
                    }

                    meshes[list].transforms.add({split.placement.translationVector(),
                                                 split.placement.rotation.toQuaternion(),
                                                 split.placement.scaleVector()})
                }
            }
        }

        // Without a sheared placement, a single mesh needs no node of its own.
        if meshes.count == 1 and
           meshes[0].part.prim == NoPrim and
           meshes[0].sheared.isEmpty() and
           not meshes[0].transforms.isEmpty()
        {
            .placeMesh(index, meshes[0].part.mesh)
            builder.scene.nodes[index].instances = #move meshes[0].transforms
            return
        }

        var skeletons: HashSet!{u32}     // Skeletons that the node holds already.
        for ref list in meshes
        {
            let part = ref list.part
            let name = builder.scene.meshes[part.mesh].name
            if not list.transforms.isEmpty()
            {
                let child = try .addNode(name, part.prim)
                .placeMesh(child, part.mesh)
                builder.scene.nodes[child].instances = #move list.transforms
                builder.scene.nodes[index].children.add(child)
                if part.skeleton != NoPrim and not skeletons.contains(part.skeleton)
                {
                    skeletons.add(part.skeleton)
                    try .addSkeleton(index, part)
                }
            }

            for placed in list.sheared
            {
                let child = try .addNode(name, NoPrim)
                builder.scene.nodes[child].matrix    = placed.toMatrix4x4()
                builder.scene.nodes[child].hasMatrix = true
                builder.scene.nodes[index].children.add(child)
                if part.prim == NoPrim
                {
                    .placeMesh(child, part.mesh)
                    continue
                }

                let inner = try .addNode(name, part.prim)
                .placeMesh(inner, part.mesh)
                builder.scene.nodes[child].children.add(inner)
                if part.skeleton != NoPrim
                {
                    try .addSkeleton(child, part)
                }
            }
        }
    }

    // Adds under node `parent` the skeleton of `part`, which `finishSkeletons` gives its joints. The
    // instances of the mesh share its pose.
    private mtd addSkeleton(parent: u32, part: *const MeshPlacement) fail
    {
        let builder   = .builder
        let index     = try .addNode(builder.nameOf(part.skeleton), part.skeleton)
        let split     = part.skeletonTransform.decomposed()
        with let node = ref builder.scene.nodes[index]
        {
            .translation = split.placement.translationVector()
            .rotation    = split.placement.rotation.toQuaternion()
            .scale       = split.placement.scaleVector()
            if not split.isExact
            {
                .matrix    = part.skeletonTransform.toMatrix4x4()
                .hasMatrix = true
            }
        }

        builder.scene.nodes[parent].children.add(index)
    }

    private mtd countInstances(prim: u32, count: u64) fail
    {
        .instanceCount += count
        if .instanceCount > .builder.options.maxInstances
        {
            fail limitError("USD scene exceeds the limit of % instances at %",
                            .builder.options.maxInstances,
                            .builder.stage.pathOf(prim))
        }
    }

    // Returns the meshes under the prototype `prototype` of the instancer `prim`. A prototype
    // inherits from the prims around it, not from the instancer that repeats it.
    private mtd prototypeMeshes(prim, prototype: u32)->Array!{MeshPlacement} fail
    {
        var result: #returntype
        let builder = .builder
        if prototype == NoPrim
        {
            return result
        }

        var chain: Array!{u32}
        var current = builder.stage.prims[prototype].parent
        while current < builder.stage.prims.count and current != prim
        {
            chain.add(current)
            current = builder.stage.prims[current].parent
        }

        var stack = builder.primStack
        if current != prim
        {
            stack.clear()
        }

        for ancestor in chain.reversed()
        {
            stack.add(ancestor)
        }

        let outer = #move builder.primStack
        builder.primStack = #move stack
        defer builder.primStack = #move outer
        try .collectMeshes(prototype, prototype, Affine.Identity, "default", ref result)
        return result
    }

    // Appends to `result` the visible meshes of `prim` and of its descendants, `around` being the
    // transform of its parent relative to the instance of `prototype`.
    private mtd collectMeshes(prim, prototype: u32, around: Affine, inheritedPurpose: string, result: *Array!{MeshPlacement}) fail
    {
        let builder = .builder
        let element = ref builder.stage.prims[prim]
        let purpose = element.tokenAt("purpose", builder.timeStart, inheritedPurpose)
        if not isActive(element) or
           isAbstractType(element.typeName) or
           element.tokenAt("visibility", builder.timeStart, "inherited") == "invisible"
        {
            return
        }

        try .enter(prim)
        defer .leave()
        builder.primStack.add(prim)
        defer builder.primStack.removeBack()
        var world = around
        if isTransformable(element.typeName)
        {
            let transform = LocalTransform.read(element)
            world = transform.matrixAt(builder.timeStart).multiplied(around)
            if transform.isAnimated()
            {
                builder.ignore("UsdGeomPointInstancer animated transforms in prototypes")
            }
        }

        let isDrawn = purpose != "guide" and purpose != "proxy"
        if element.typeName == "PointInstancer"
        {
            if isDrawn
            {
                try .collectInstances(prim, world, result)
            }

            return
        }

        if isDrawn and isDrawable(element.typeName)
        {
            let mesh = try .meshOf(prim)
            if mesh != NoMesh
            {
                result.add(.placementOf(mesh, prim, prototype, world))
            }
        }
        else if isDrawn
        {
            if Utf8.endsWith(element.typeName, "Light") or element.typeName == "Camera"
            {
                builder.ignore("UsdGeomPointInstancer lights and cameras in prototypes")
            }
            else if let feature = ignoredSchema(element.typeName)
            {
                builder.ignore(feature)
            }
        }

        for child in builder.childrenOf(prim) where builder.stage.prims[child].specifier == .Def
        {
            try .collectMeshes(child, prototype, world, purpose, result)
        }
    }

    // Returns the placement of `mesh`, read from `prim` at `world` relative to the instance of
    // `prototype`, with the skeleton that moves it.
    private mtd placementOf(mesh, prim, prototype: u32, world: Affine)->MeshPlacement
    {
        let builder   = .builder
        let source    = ref builder.scene.meshes[mesh]
        let isSkinned = source.isSkinned()
        var result    = MeshPlacement{mesh: mesh, transform: world}
        if not isSkinned and (source.targetCount() == 0 or .pointChannels.contains(mesh))
        {
            return result
        }

        result.prim     = prim
        result.skeleton = inheritedTarget(builder, ancestorsOf(builder, prim).toSlice(), "skel:skeleton", "Skeleton")
        if isSkinned
        {
            result.transform = Affine.Identity
        }

        // Climb from the skeleton to the prototype.
        var current = result.skeleton
        var place   = Affine.Identity
        while current != NoPrim
        {
            let element = ref builder.stage.prims[current]
            if isTransformable(element.typeName)
            {
                place = place.multiplied(LocalTransform.read(element).matrixAt(builder.timeStart))
            }

            if current == prototype
            {
                result.skeletonTransform = place
                return result
            }

            current = element.parent
        }

        result.skeletonTransform = Affine.Identity
        if result.skeleton != NoPrim
        {
            builder.ignore("UsdSkel skeletons outside of the instanced prototype")
        }

        return result
    }

    // Appends to `result` the meshes that the instancer `prim`, itself in a prototype, places.
    private mtd collectInstances(prim: u32, world: Affine, result: *Array!{MeshPlacement}) fail
    {
        let set = try .readInstances(prim)
        for prototype, slot in set.prototypes
        {
            let parts = try .prototypeMeshes(prim, prototype)
            for instance in set.instances where instance.prototype == slot
            {
                try .countInstances(prim, parts.count)
                for part in parts
                {
                    var placed: MeshPlacement = part
                    placed.transform = part.transform.multiplied(instance.transform).multiplied(world)
                    result.add(placed)
                }
            }
        }
    }

    // Reads the instances of the point instancer `prim`, without those it hides.
    private mtd readInstances(prim: u32)->InstanceSet fail
    {
        var result: #returntype
        let builder = .builder
        let element = ref builder.stage.prims[prim]
        let path    = builder.stage.pathOf(prim)
        let code    = builder.timeStart
        if let relation = element.property("prototypes")
        {
            for list in [ref relation.targets.explicit, ref relation.targets.prepended, ref relation.targets.added, ref relation.targets.appended]
            {
                for target in deref list
                {
                    result.prototypes.add(builder.findPrim(target.toString()))
                }
            }
        }

        // Every array is read at the first second: an instance cannot be animated in the scene.
        func numbers(element: *const Prim, name: string, code: f64, width, count: u64)->Array!{f32}
        {
            let value = element.property(name)?.valueAt(code)
            if value == null or elementLayout(value.type).count != width or value.count() != count
            {
                return {}
            }

            return value.floats()
        }

        let indexValue = element.property("protoIndices")?.valueAt(code)
        let indices    = indexValue != null ? integersOf(indexValue) : Array!{s64}{}
        let positions  = numbers(element, "positions", code, 3, indices.count)
        if positions.isEmpty() and not indices.isEmpty()
        {
            fail invalidError("USD instancer % does not have one position for each of its % instances", path, indices.count)
        }

        if let animated = element.property("positions") where animated.sampleCount() > 1
        {
            builder.ignore("UsdGeomPointInstancer.positions.timeSamples")
        }

        let scales       = numbers(element, "scales", code, 3, indices.count)
        var orientations = numbers(element, "orientationsf", code, 4, indices.count)
        if orientations.isEmpty()
        {
            orientations = numbers(element, "orientations", code, 4, indices.count)
        }

        // Instances are hidden by their identifier, or by their position without identifiers.
        var hidden: HashSet!{s64}
        if let value = element.property("invisibleIds")?.valueAt(code)
        {
            for id in integersOf(value)
            {
                hidden.add(id)
            }
        }

        if let inactive = element.field("inactiveIds")
        {
            for ref entry in inactive.entries where entry.name != "delete" and entry.name != "reorder"
            {
                for id in integersOf(ref entry.value)
                {
                    hidden.add(id)
                }
            }
        }

        let idValue = element.property("ids")?.valueAt(code)
        var ids     = idValue != null ? integersOf(idValue) : Array!{s64}{}
        for prototype, index in indices
        {
            if prototype < 0 or cast(u64, prototype) >= result.prototypes.count
            {
                fail invalidError("USD instancer % has an instance % of prototype % beyond its % prototypes",
                                  path,
                                  index,
                                  prototype,
                                  result.prototypes.count)
            }

            if hidden.contains(ids.count == indices.count ? ids[index] : cast(s64, index))
            {
                continue
            }

            var placement: Placement
            for axis in 3
            {
                placement.translation[axis] = positions[index * 3 + axis]
                if not scales.isEmpty()
                {
                    placement.scale[axis] = scales[index * 3 + axis]
                }
            }

            if not orientations.isEmpty()
            {
                let at = index * 4
                placement.rotation = Rotation{
                    orientations[at],
                    orientations[at + 1],
                    orientations[at + 2],
                    orientations[at + 3]}.normalized()
            }

            if not placement.isFinite()
            {
                fail invalidError("USD instancer % has an instance % that is not finite", path, index)
            }

            result.instances.add({cast(u32, prototype), Affine.ofPlacement(placement)})
        }

        return result
    }
}
