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
private struct MeshPlacement
{
    mesh:      u32
    transform: Affine
}

// The placements of one mesh by one point instancer.
private struct MeshInstances
{
    mesh:       u32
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

        let wasPlacing = .isPlacingInstances
        .isPlacingInstances = true
        defer .isPlacingInstances = wasPlacing
        for prototype, slot in set.prototypes
        {
            let parts = try .prototypeMeshes(prim, prototype)
            for part in parts
            {
                let list = slots.add(part.mesh, meshes.count, updateValue: false).value
                if list == meshes.count
                {
                    meshes.add(MeshInstances{mesh: part.mesh})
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
        if meshes.count == 1 and meshes[0].sheared.isEmpty() and not meshes[0].transforms.isEmpty()
        {
            builder.scene.nodes[index].mesh      = meshes[0].mesh
            builder.scene.nodes[index].instances = #move meshes[0].transforms
            return
        }

        for ref list in meshes
        {
            let name = builder.scene.meshes[list.mesh].name
            if not list.transforms.isEmpty()
            {
                let child = try .addNode(name, NoPrim)
                builder.scene.nodes[child].mesh      = list.mesh
                builder.scene.nodes[child].instances = #move list.transforms
                builder.scene.nodes[index].children.add(child)
            }

            for placed in list.sheared
            {
                let child = try .addNode(name, NoPrim)
                builder.scene.nodes[child].mesh      = list.mesh
                builder.scene.nodes[child].matrix    = placed.toMatrix4x4()
                builder.scene.nodes[child].hasMatrix = true
                builder.scene.nodes[index].children.add(child)
            }
        }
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
        try .collectMeshes(prototype, Affine.Identity, "default", ref result)
        return result
    }

    // Appends to `result` the visible meshes of `prim` and of its descendants, `around` being the
    // transform of its parent relative to the instance.
    private mtd collectMeshes(prim: u32, around: Affine, inheritedPurpose: string, result: *Array!{MeshPlacement}) fail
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
            world = LocalTransform.read(element).matrixAt(builder.timeStart).multiplied(around)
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
                result.add({mesh, world})
            }
        }

        for child in builder.childrenOf(prim) where builder.stage.prims[child].specifier == .Def
        {
            try .collectMeshes(child, world, purpose, result)
        }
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
                    result.add({part.mesh, part.transform.multiplied(instance.transform).multiplied(world)})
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
