#global namespace Blender

using Core, Core.Math, Core.Errors

private const MaxObjectDepth = 1024_u64

private const MeshObject                   = 1_u64
private const LightObject                  = 10_u64
private const CameraObject                 = 11_u64
private const BaseVisibleInDefaultViewport = 1_u64 << 4

private struct PendingSkin
{
    node, rig: u32
    ownJoint:  bool
}

struct Builder
{
    document:              *const Document
    materialStore:         MaterialStore
    animation:             AnimationStore
    views:                 ViewObjects
    options:               ImportOptions
    scene:                 Scene
    private axisTransform: Matrix4x4
    private objects:       HashTable!{u64, u32}
    private activeObjects: Array!{u64}
    private selected:      HashTable!{u64, bool}
    private meshes:        HashTable!{String, u32}
    private rigs:          Array!{ArmatureRig}
    private armatures:     HashTable!{u64, u32}
    private pendingSkins:  Array!{PendingSkin}
    private usedVertices, usedIndices, usedMorphOffsets: u64
}

impl Builder
{
    mtd build() fail
    {
        var savedLayer: u64
        let sceneBlock = try .currentScene(ref savedLayer)
        var unit       = 1_f32
        if let block = sceneBlock
        {
            let record = try .document.record(deref block, "Scene")
            if let field = .document.schema.find(record.structure, "unit")
            {
                let settings = try .document.embedded(record, deref field)
                let system   = try .document.fieldOffset(settings, try .document.field(settings, "system"), 1)
                if .document.reader.number(system, 1)
                {
                    let scale = try .document.fieldOffset(settings, try .document.field(settings, "scale_length"), 4)
                    unit = .document.reader.floatAt(scale)
                    if unit <= 0 or not Math.isFinite(unit)
                    {
                        fail invalidError("Blender scene has an invalid unit scale")
                    }
                }
            }

            try .views.sceneAspect(record)
            try .animation.setTime(record)
            let collection = try .document.pointer(record, try .document.field(record, "master_collection"))
            if collection
            {
                var visible: HashTable!{u64, bool}
                let hasLayer = try .readViewportObjects(record, savedLayer, ref visible)
                try .selectCollection(collection, record.owner, hasLayer ? ref visible : null)
            }
        }
        else
        {
            for block in .document.blocks where block.code == #run blockCode("OB")
            {
                try .selectObject(block.address)
            }
        }

        .views.unit = unit
        let up = Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2)
        .axisTransform = Matrix4x4.createTRS({}, up, {unit, unit, unit})
        for address, index in .activeObjects
        {
            discard try .addObject(address, 0)
            if index % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        if not .pendingSkins.isEmpty()
        {
            let worlds = .scene.worldTransforms()
            for binding in .pendingSkins
            {
                let skin = try .rigs[binding.rig].skin(ref .scene, worlds.toSlice(), binding.node, binding.ownJoint)
                .scene.nodes[binding.node].skin = cast(u32, .scene.skins.count)
                .scene.skins.add(#move skin)
            }
        }

        try .animation.publish(ref .scene)
        if .scene.meshes.isEmpty() and .scene.cameras.isEmpty() and .scene.lights.isEmpty() and
           .scene.animations.isEmpty() and .rigs.isEmpty()
        {
            fail UnsupportedFormatError{"Blender scene contains no supported meshes, cameras, lights or animation"}
        }
    }

    private mtd const currentScene(savedLayer: *u64)->maybe *const Block fail
        where result from .document
    {
        for block in .document.blocks where block.code == #run blockCode("GLOB")
        {
            let fileGlobal = try .document.record(block, "FileGlobal")
            let address    = try .document.pointer(fileGlobal, try .document.field(fileGlobal, "curscene"))
            if address
            {
                if let block = .document.blockAt(address)
                {
                    deref savedLayer = try .document.pointerIf(fileGlobal, "cur_view_layer")
                    return block
                }

                fail invalidError("Blender current scene does not name a stored block")
            }
        }

        for ref block in .document.blocks where block.code == #run blockCode("SC")
        {
            return block
        }

        return null
    }

    // The saved bases are the scene's view-layer membership with visibility
    // evaluated across all collection paths. Use the viewport flag, as in Scope.
    private mtd const readViewportObjects(sceneRecord: Record, savedLayer: u64, visible: *HashTable!{u64, bool})->bool fail
    {
        let field = .document.schema.find(sceneRecord.structure, "view_layers")
        if not field
        {
            return false
        }

        let layers = try .document.embedded(sceneRecord, deref field)
        let first  = try .document.pointerIf(layers, "first")
        if not first
        {
            return false
        }

        let layer = try .document.record(try .document.requireBlock(savedLayer ? savedLayer : first, sceneRecord.owner), "ViewLayer")
        let bases = .document.schema.find(layer.structure, "object_bases")
        if not bases
        {
            return false
        }

        let list    = try .document.embedded(layer, deref bases)
        var address = try .document.pointerIf(list, "first")
        var seen: HashTable!{u64, bool}
        while address
        {
            if seen.contains(address)
            {
                fail invalidError("Blender view layer contains a cycle in its object bases")
            }

            seen.add(address, true)
            let base = try .document.record(try .document.requireBlock(address, layer.owner), "Base")
            let flags = try .document.numberIf(base, "flag")
            let objectAddress = try .document.pointerIf(base, "object")
            if objectAddress and (flags & BaseVisibleInDefaultViewport)
            {
                visible.add(objectAddress, true)
            }

            address = try .document.pointerIf(base, "next")
            if seen.count % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        return true
    }

    private mtd selectCollection(address, owner: u64, visible: maybe *const HashTable!{u64, bool}) fail
    {
        var pending:     Array!{Block}
        var collections: HashTable!{u64, bool}
        var links:       HashTable!{u64, bool}
        pending.add(try .document.requireBlock(address, owner))
        while not pending.isEmpty()
        {
            let block = pending.popBack()
            if collections.contains(block.address)
            {
                continue
            }

            collections.add(block.address, true)
            let group = try .document.record(block, "Collection")
            var link  = try .collectionList(group, "gobject")
            while link and not links.contains(link)
            {
                links.add(link, true)
                let item = try .document.record(try .document.requireBlock(link, group.owner), "CollectionObject")
                let objectAddress = try .document.pointer(item, try .document.field(item, "ob"))
                if objectAddress and (not visible or visible.contains(objectAddress))
                {
                    try .selectObject(objectAddress)
                }

                link = try .document.pointer(item, try .document.field(item, "next"))
            }

            link = try .collectionList(group, "children")
            while link and not links.contains(link)
            {
                links.add(link, true)
                let child        = try .document.record(try .document.requireBlock(link, group.owner), "CollectionChild")
                let childAddress = try .document.pointer(child, try .document.field(child, "collection"))
                if childAddress
                {
                    pending.add(try .document.requireBlock(childAddress, group.owner))
                }

                link = try .document.pointer(child, try .document.field(child, "next"))
            }

            try checkImportCancellation("Blender")
        }
    }

    private mtd const collectionList(group: Record, name: string)->u64 fail
    {
        let list = try .document.embedded(group, try .document.field(group, name))
        return try .document.pointer(list, try .document.field(list, "first"))
    }

    private mtd selectObject(address: u64) fail
    {
        if .selected.contains(address)
        {
            return
        }

        let block = try .document.requireBlock(address)
        if block.code == #run blockCode("ID")
        {
            .scene.noteIgnored("Blender linked libraries")
            return
        }

        let object = try .document.record(block, "Object")
        let kind   = try .document.numberIf(object, "type")
        let animatedEmpty = kind == 0 and (try .document.pointerIf(object, "adt")) != 0
        if kind == MeshObject or kind == CameraObject or kind == LightObject or kind == ArmatureObject or animatedEmpty
        {
            .selected.add(address, true)
            .activeObjects.add(address)
        }
    }

    private mtd addObject(address, depth: u64)->u32 fail
    {
        let pending = Swag.U32.Max
        if let entry = .objects.tryFind(address)
        {
            if entry.value == pending
            {
                fail invalidError("Blender object hierarchy contains a cycle")
            }

            return entry.value
        }

        if depth >= MaxObjectDepth
        {
            fail UnsupportedFormatError{"Blender object hierarchy is too deep"}
        }

        .objects.add(address, pending)
        let object        = try .document.record(try .document.requireBlock(address), "Object")
        let parentAddress = try .document.pointer(object, try .document.field(object, "parent"))
        var parent        = pending
        if parentAddress
        {
            let block = try .document.requireBlock(parentAddress)
            if block.code == #run blockCode("OB")
            {
                parent = try .addObject(parentAddress, depth + 1)
            }
            else
            {
                .scene.noteIgnored("Blender linked libraries")
            }
        }

        var node = Node{name: try .document.idName(object), hasMatrix: true}
        var adjustment = .axisTransform
        if parent != pending
        {
            adjustment = try .document.objectParentInverse(object)
            let parentType = try .document.objectParentType(object)
            if parentType == BoneParent
            {
                let boneName = try .document.name(object, try .document.field(object, "parsubstr"))
                let rig      = .armatures.tryFind(parentAddress)
                let bone     = rig ? .rigs[rig.value].findBone(boneName.toString()) : null
                if bone
                {
                    let factor = try .document.floatIf(object, "parent_bone_head_tail_factor", 1)
                    adjustment = adjustment.multiplied(bone.attachment(factor))
                    parent     = bone.node
                }
                else
                {
                    .scene.noteIgnored(Format.toString("Blender missing parent bone % for %", boneName, node.name).toString())
                }
            }
            else if parentType != ObjectParent and parentType != SkeletonParent
            {
                .scene.noteIgnored(Format.toString("Blender unsupported vertex or path parent for %", node.name).toString())
            }
        }

        node.matrix = try .document.objectTransform(object, adjustment)
        let data = try .document.pointerIf(object, "data")
        let kind = try .document.numberIf(object, "type")
        var skin = PendingSkin{rig: pending}
        if .selected.contains(address)
        {
            if data
            {
                switch kind
                {
                case MeshObject:
                    let armature = try .document.armatureModifier(object, ref .scene)
                    if armature
                    {
                        discard try .addObject(armature, depth + 1)
                        if let entry = .armatures.tryFind(armature)
                        {
                            skin.rig = entry.value
                        }
                    }

                    node.mesh = try .addMesh(data, object, ref skin)
                    if node.mesh != NoMesh
                    {
                        node.weights = .scene.meshes[node.mesh].weights
                    }

                case CameraObject:
                    node.camera = try .views.camera(data, ref .scene)

                case LightObject:
                    node.light = try .views.light(data, ref .scene)
                }
            }
        }

        if .scene.nodes.count >= Math.min(.options.maxNodes, cast(u64, Swag.U32.Max))
        {
            fail limitError("Blender scene exceeds the output node limit")
        }

        let index = cast(u32, .scene.nodes.count)
        .scene.nodes.add(#move node)
        if parent != pending
        {
            .scene.nodes[parent].children.add(index)
        }
        else
        {
            .scene.roots.add(index)
        }

        .objects.add(address, index)
        try .animation.addObject(address, index, object, adjustment)
        if kind == ArmatureObject and data
        {
            var rig = ArmatureRig{node: index}
            try rig.read(.document, object, data, .options.maxNodes, ref .scene)
            if not rig.joints.isEmpty()
            {
                for pose in rig.poses
                {
                    try .animation.addBone(address, pose.node, pose.channel, pose.restLocal, pose.connected)
                }

                rig.poses.clear()
                .armatures.add(address, cast(u32, .rigs.count))
                .rigs.add(#move rig)
            }
        }

        if skin.rig != pending
        {
            skin.node = index
            .pendingSkins.add(skin)
        }

        return index
    }

    private mtd addMesh(address: u64, object: Record, skin: *PendingSkin)->u32 fail
    {
        let block = try .document.requireBlock(address)
        if block.code == #run blockCode("ID")
        {
            .scene.noteIgnored("Blender linked libraries")
            skin.rig = Swag.U32.Max
            return NoMesh
        }

        let record = try .document.record(block, "Mesh")
        let slots  = try meshMaterials(.document, record, object)
        var key    = Format.toString("%", address)
        for binding in slots
        {
            key += Format.toString(":%", binding)
        }

        var source = try MeshSource.read(.document, record)
        var weights: JointInfluences
        if skin.rig != Swag.U32.Max
        {
            weights = try .document.rigWeights(record, object, source.vertexCount, ref .rigs[skin.rig])
            if weights.influences.isEmpty()
            {
                skin.rig = Swag.U32.Max
            }
        }

        if skin.rig == Swag.U32.Max
        {
            if let mesh = .meshes.tryFind(key)
            {
                return mesh.value
            }
        }

        let shapes = try ShapeKeys.read(.document, record, source.vertexCount, ref .scene)
        if shapes.basis.offset
        {
            source.positions = shapes.basis
        }

        let maxVertices  = Math.min(.options.maxVertices, cast(u64, Swag.U32.Max))
        let remaining    = maxVertices - .usedVertices
        var assigned, shapeVertices: Array!{u32}
        let shapeSources = (shapes.targetCount or skin.rig != Swag.U32.Max) ? ref shapeVertices : null
        var primitive    = try source.build(.document, remaining, .options.maxIndices - .usedIndices, slots.count, ref assigned, shapeSources)
        if primitive.indices.isEmpty()
        {
            skin.rig = Swag.U32.Max
            .meshes.add(key, NoMesh)
            return NoMesh
        }

        .usedIndices += primitive.indices.count
        var mesh: Mesh
        mesh.name = try .document.idName(record)
        let morphBudget = MaxMorphOffsets - .usedMorphOffsets
        try shapes.apply(.document, ref primitive, shapeVertices.toSlice(), ref mesh.weights, morphBudget)
        if skin.rig != Swag.U32.Max
        {
            let ownJoint = cast(u32, .rigs[skin.rig].joints.count)
            skin.ownJoint = weights.apply(ref primitive, shapeVertices.toSlice(), ownJoint)
        }

        if slots.count <= 1
        {
            if not slots.isEmpty()
            {
                primitive.material = try .materialStore.material(slots[0], ref .scene)
            }

            try .appendPrimitive(ref mesh, #move primitive, maxVertices)
        }
        else
        {
            let partitionBudget = shapes.targetCount ? Math.min(remaining, morphBudget / shapes.targetCount) : remaining
            var parts = try partitionMaterials(ref primitive, assigned.toSlice(), slots.count, partitionBudget)
            for slot in parts.count where not parts[slot].indices.isEmpty()
            {
                var part = #move parts[slot]
                part.material     = try .materialStore.material(slots[slot], ref .scene)
                try .appendPrimitive(ref mesh, #move part, maxVertices)
            }
        }

        let index = cast(u32, .scene.meshes.count)
        .scene.meshes.add(#move mesh)
        if skin.rig == Swag.U32.Max
        {
            .meshes.add(key, index)
        }

        return index
    }

    // Generate the frame on the bound part, after its skin and shape streams are in place.
    private mtd appendPrimitive(mesh: *Mesh, part: #move Primitive, maxVertices: u64) fail
    {
        var primitive = #move part
        if primitive.material < .scene.materials.count
        {
            let material = ref .scene.materials[primitive.material]
            if material.readsTangentFrame()
            {
                try checkImportCancellation("Blender")
                discard primitive.generateTangents(material.tangentTexCoord())
                try checkImportCancellation("Blender")
            }
        }

        let vertices = primitive.positions.count
        let offsets  = vertices * primitive.targets.count
        if vertices > maxVertices - .usedVertices
        {
            fail limitError("Blender tangent generation exceeds the output vertex limit")
        }

        if offsets > MaxMorphOffsets - .usedMorphOffsets
        {
            fail limitError("Blender tangent generation exceeds the morph offset limit")
        }

        .usedVertices     += vertices
        .usedMorphOffsets += offsets
        mesh.primitives.add(#move primitive)
    }
}
