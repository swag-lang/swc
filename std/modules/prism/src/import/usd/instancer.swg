#global namespace Usd

using Core, Core.Math

// Instances that get a node of their own to move, and keyframes over all of them, past which a set is
// drawn as it starts.
private const MinMovingInstances = 16_384_u64
private func maxMovingInstances()->u64 => hostLimit(MinMovingInstances, 16384)

private const MinInstanceKeys = 4_000_000_u64
private func maxInstanceKeys()->u64 => hostLimit(MinInstanceKeys, 64)

// One instance of a point instancer.
private struct PointInstance
{
    prototype: u32     // Position in the prototypes of the instancer.
    index:     u32     // Position in the arrays of the instancer.
    placement: Placement
}

private struct InstanceSet
{
    prototypes: Array!{u32}     // Prims to repeat; `NoPrim` for a path that leads nowhere.
    instances:  Array!{PointInstance}     // The visible instances.
    tracks:     Array!{InstanceTrack}     // What moves them, empty for a still set.
}

// The keyframes of one array of a point instancer.
private struct InstanceTrack
{
    path:   AnimationPath
    times:  Array!{f32}
    values: Array!{Array!{f32}}     // The whole array, per time.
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
    skeletonTransform: Affine           // Its place relative to the instance, at the first second.
    mover:             u32 = NoPrim     // Prototype under which an animation moves the skeleton, if any.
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
        let set     = try .readInstances(prim, canMove: true)
        if not set.tracks.isEmpty()
        {
            try .placeMovingInstances(index, prim, ref set)
            return
        }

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
                    let placed = part.transform.multiplied(Affine.ofPlacement(instance.placement))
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

    // Gives node `index` one child per instance of `set`, which its tracks move, with the meshes of
    // its prototype under it.
    private mtd placeMovingInstances(index, prim: u32, set: *const InstanceSet) fail
    {
        let builder = .builder
        for prototype, slot in set.prototypes
        {
            let parts = try .prototypeMeshes(prim, prototype)
            for ref instance in set.instances where instance.prototype == slot and not parts.isEmpty()
            {
                try .countInstances(prim, parts.count)
                let mover     = try .addNode(builder.nameOf(prototype), NoPrim)
                with let node = ref builder.scene.nodes[mover]
                {
                    .translation = instance.placement.translationVector()
                    .rotation    = instance.placement.rotation.toQuaternion()
                    .scale       = instance.placement.scaleVector()
                }

                builder.scene.nodes[index].children.add(mover)
                for ref track in set.tracks
                {
                    var sampler = track.samplerOf(instance.index)
                    if sampler.components
                    {
                        .addTrack(mover, track.path, ref sampler)
                    }
                }

                var skeletons: HashSet!{u32}
                for ref part in parts
                {
                    let child = try .addNode(builder.scene.meshes[part.mesh].name, part.prim)
                    .placeMesh(child, part.mesh)
                    .placePart(child, part.transform)
                    builder.scene.nodes[mover].children.add(child)
                    if part.skeleton != NoPrim and not skeletons.contains(part.skeleton)
                    {
                        skeletons.add(part.skeleton)
                        try .addSkeleton(mover, part)
                    }
                }
            }
        }
    }

    // Places node `index` by `transform`.
    private mtd placePart(index: u32, transform: Affine)
    {
        let split     = transform.decomposed()
        with let node = ref .builder.scene.nodes[index]
        {
            .translation = split.placement.translationVector()
            .rotation    = split.placement.rotation.toQuaternion()
            .scale       = split.placement.scaleVector()
            if not split.isExact
            {
                .matrix    = transform.toMatrix4x4()
                .hasMatrix = true
            }
        }
    }

    // Adds under node `parent` the skeleton of `part`, which `finishSkeletons` gives its joints. The
    // instances of the mesh share its pose. One that moves keeps the prims around it as nodes.
    private mtd addSkeleton(parent: u32, part: *const MeshPlacement) fail
    {
        let builder = .builder
        if part.mover != NoPrim
        {
            var chain: Array!{u32}
            var current = part.skeleton
            while current != part.mover
            {
                chain.add(current)
                current = builder.stage.prims[current].parent
            }

            chain.add(part.mover)
            var above = parent
            for prim in chain.reversed()
            {
                let element = ref builder.stage.prims[prim]
                if prim != part.skeleton and not isTransformable(element.typeName)
                {
                    continue
                }

                let node = try .addNode(builder.nameOf(prim), prim == part.skeleton ? prim : NoPrim)
                if isTransformable(element.typeName)
                {
                    discard try .placeNode(node, prim, LocalTransform.read(element))
                }

                builder.scene.nodes[above].children.add(node)
                above = node
            }

            return
        }

        let index = try .addNode(builder.nameOf(part.skeleton), part.skeleton)
        .placePart(index, part.skeletonTransform)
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
        try .collectMeshes(prototype, prototype, Affine.Identity, false, "default", ref result)
        return result
    }

    // Appends to `result` the visible meshes of `prim` and of its descendants, `around` being the
    // transform of its parent relative to the instance of `prototype`, which changes over time when
    // it `isMoving`: only a skeleton follows it.
    private mtd collectMeshes(prim, prototype: u32, around: Affine, isMoving: bool, inheritedPurpose: string, result: *Array!{MeshPlacement}) fail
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
        var world  = around
        var moving = isMoving
        if isTransformable(element.typeName)
        {
            let transform = LocalTransform.read(element)
            world  = transform.matrixAt(builder.timeStart).multiplied(around)
            moving = moving or transform.isAnimated()
        }

        let isDrawn = purpose != "guide" and purpose != "proxy"
        if element.typeName == "PointInstancer"
        {
            if isDrawn
            {
                .reportMoving(moving)
                try .collectInstances(prim, world, result)
            }

            return
        }

        if isDrawn and isDrawable(element.typeName)
        {
            let mesh = try .meshOf(prim)
            if mesh != NoMesh
            {
                let part = .placementOf(mesh, prim, prototype, world)
                .reportMoving(moving and not builder.scene.meshes[mesh].isSkinned())
                result.add(part)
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
            try .collectMeshes(child, prototype, world, moving, purpose, result)
        }
    }

    // Names as ignored the movement of a part of a prototype, when it has one.
    private mtd reportMoving(isMoving: bool)
    {
        if isMoving
        {
            .builder.ignore("UsdGeomPointInstancer animated transforms in prototypes")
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
        var moves   = false
        while current != NoPrim
        {
            let element = ref builder.stage.prims[current]
            if isTransformable(element.typeName)
            {
                let transform = LocalTransform.read(element)
                place = place.multiplied(transform.matrixAt(builder.timeStart))
                moves = moves or transform.isAnimated()
            }

            if current == prototype
            {
                result.skeletonTransform = place
                result.mover = moves ? prototype : NoPrim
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
        let set = try .readInstances(prim, canMove: false)
        for prototype, slot in set.prototypes
        {
            let parts = try .prototypeMeshes(prim, prototype)
            for instance in set.instances where instance.prototype == slot
            {
                try .countInstances(prim, parts.count)
                for part in parts
                {
                    var placed: MeshPlacement = part
                    placed.transform = part.transform.multiplied(Affine.ofPlacement(instance.placement)).multiplied(world)
                    result.add(placed)
                }
            }
        }
    }

    // Reads the instances of the point instancer `prim`, without those it hides, and what moves them
    // when they `canMove`. What stays as it starts is listed as ignored.
    private mtd readInstances(prim: u32, canMove: bool)->InstanceSet fail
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

        func numbers(element: *const Prim, name: string, code: f64, width, count: u64)->Array!{f32}
        {
            let property = element.property(name)
            let value    = property?.valueAt(code)
            if value == null or elementLayout(value.type).count != width or value.count() != count
            {
                return {}
            }

            return property!.floatsAt(code)
        }

        let indexValue = element.property("protoIndices")?.valueAt(code)
        let indices    = indexValue != null ? integersOf(indexValue) : Array!{s64}{}
        let positions  = numbers(element, "positions", code, 3, indices.count)
        if positions.isEmpty() and not indices.isEmpty()
        {
            fail invalidError("USD instancer % does not have one position for each of its % instances", path, indices.count)
        }

        let scales       = numbers(element, "scales", code, 3, indices.count)
        var turnName     = "orientationsf"
        var orientations = numbers(element, turnName, code, 4, indices.count)
        if orientations.isEmpty()
        {
            turnName     = "orientations"
            orientations = numbers(element, turnName, code, 4, indices.count)
        }

        // An instance has no place for values of its own.
        for ref property in element.properties where property.name.startsWith("primvars:")
        {
            let interpolation = findField(property.metadata.toSlice(), "interpolation")
            if interpolation == null
            {
                continue
            }

            switch interpolation.text()
            {
            case "vertex", "varying", "faceVarying": builder.ignore("UsdGeomPointInstancer per-instance primvars")
            }
        }

        // An instance keeps its prototype, and its place in the arrays tells it from the others.
        var isStable: bool = true
        for name in ["protoIndices", "ids", "invisibleIds"]
        {
            if let property = element.property(name) where property.varies()
            {
                isStable = isStable and name == "invisibleIds"
                builder.ignore(Format.toString("UsdGeomPointInstancer.%.timeSamples", name))
            }
        }

        let names: [3] string        = ["positions", turnName, "scales"]
        let paths: [3] AnimationPath = [.Translation, .Rotation, .Scale]
        let rests: [3] u64           = [positions.count, orientations.count, scales.count]
        for name, slot in names
        {
            let property = element.property(name)
            if property == null or not property.varies() or indices.isEmpty()
            {
                continue
            }

            var track = InstanceTrack{path: paths[slot]}
            if not canMove or
               not isStable or
               rests[slot] == 0 or
               indices.count > maxMovingInstances() or
               not try .readTrack(property, path, indices.count, ref track)
            {
                builder.ignore(Format.toString("UsdGeomPointInstancer.%.timeSamples", name))
                continue
            }

            result.tracks.add(#move track)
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
            for axis in 3_u32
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

            result.instances.add({cast(u32, prototype), cast(u32, index), placement})
        }

        return result
    }

    // Reads into `track` the samples of `property`, an array over the `count` instances of the
    // instancer at `path`. Returns `false` when they do not all hold every instance, or are too many
    // to keep.
    private mtd readTrack(property: *const Property, path: string, count: u64, track: *InstanceTrack)->bool fail
    {
        let width = cast(u64, track.path.components())
        if property.sampleCount() > maxInstanceKeys() / count
        {
            return false
        }

        for time, sample in property.samples.times.toSlice()[0 until property.sampleCount()]
        {
            try checkImportCancellation("USD")
            let value   = ref property.samples.values[sample]
            let seconds = .builder.seconds(time)
            if elementLayout(value.type).count != width or value.count() != count
            {
                return false
            }

            if not Math.isFinite(seconds) or (not track.times.isEmpty() and seconds <= track.times.back())
            {
                continue
            }

            var numbers = value.floats()
            for number, index in numbers where not Math.isFinite(number)
            {
                fail invalidError("USD instancer % has an instance % that is not finite", path, index / width)
            }

            if track.path == .Rotation
            {
                for index in count
                {
                    let at     = index * 4
                    let turned = Rotation{numbers[at], numbers[at + 1], numbers[at + 2], numbers[at + 3]}.normalized().toQuaternion()
                    numbers[at]     = turned.x
                    numbers[at + 1] = turned.y
                    numbers[at + 2] = turned.z
                    numbers[at + 3] = turned.w
                }
            }

            track.times.add(seconds)
            track.values.add(#move numbers)
        }

        return track.times.count > 1
    }
}

private impl InstanceTrack
{
    // Returns the keyframes of the instance `index`, without components when it keeps one value.
    mtd const samplerOf(index: u32)->AnimationSampler
    {
        let width = cast(u64, .path.components())
        let first = index * width
        var varies: bool
        for ref numbers in .values
        {
            varies = varies or not Slice.equals(numbers[first until first + width], .values[0][first until first + width])
        }

        if not varies
        {
            return {}
        }

        var result = AnimationSampler{times: .times, components: cast(u32, width), interpolation: .Linear}
        result.values.reserve(.times.count * width)
        for ref numbers in .values
        {
            result.values.add(numbers[first until first + width])
        }

        return result
    }
}
