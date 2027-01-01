#global namespace Blender

using Core, Core.Math, Core.Errors

private const MaxObjectDepth = 1024_u64
private const MaxInstanceDepth  = 64_u64
private const MinInstancedNodes = 1024_u64 * 1024
private func maxInstancedNodes()->u64 => hostLimit(MinInstancedNodes, 1024)

private const NoNode            = Swag.U32.Max

private const MeshObject                   = 1_u64
private const LightObject                  = 10_u64
private const CameraObject                 = 11_u64
private const BaseVisibleInDefaultViewport = 1_u64 << 4
private const HiddenInViewport    = 1_u64 << 0
private const DuplicateCollection = 1_u64 << 8
private const ParticleDuplicates  = 1_u64 << 11
private const ShowDuplicatorInViewport = 1_u64 << 0

private struct PendingSkin
{
    node, rig: u32
    ownJoint:  bool
}

// A mesh object whose node exists, and whose mesh and armature are still to be read.
private struct PendingMesh
{
    object:  Record
    data:    u64
    node:    u32
    address: u64     // The object, when a duplicator may place it several times.
}

private struct CollectionInstance
{
    address, owner: u64
    parent:         u32
}

private struct MeshBinding
{
    mesh:     u32
    ownJoint: bool
}

// Every placement of a collection has its own object parents and rig nodes. Meshes stay shared.
private struct Placement
{
    parent:        u32 = NoNode
    adjustment:    Matrix4x4
    objects:       HashTable!{u64, u32}
    activeObjects: Array!{u64}
    selected:      HashTable!{u64, bool}
    meshObjects:   Array!{PendingMesh}
    armatures:     HashTable!{u64, u32}
    instances:     Array!{CollectionInstance}
    duplicators:   Array!{u64}
    duplicated:    HashTable!{u64, u64}     // Each child a duplicator places, to its duplicator.
}

struct Builder
{
    document:              *const Document
    materialStore:         MaterialStore
    animation:             AnimationStore
    views:                 ViewObjects
    options:               ImportOptions
    scene:                 Scene
    private instancePath:   Array!{u64}
    private instancedNodes: u64
    private instancedMeshes: u64
    private meshes:         HashTable!{String, MeshBinding}
    private rigs:          Array!{ArmatureRig}
    private pendingSkins:  Array!{PendingSkin}
    private usedVertices, usedIndices, usedMorphOffsets, deformElements: u64
}

impl Builder
{
    mtd build() fail
    {
        var placement:  Placement
        var savedLayer: u64
        let sceneBlock = try .currentScene(ref savedLayer)
        var unit       = 1_f32
        if let block = sceneBlock
        {
            let record = try .document.record(deref block, "Scene")
            if let field = .document.schema.find(record.structure, "unit")
            {
                let settings = try .document.embedded(record, deref field)
                // A byte since 2.7, two before.
                if try .document.numberIf(settings, "system")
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
            try readWorld(.document, record, ref .materialStore, ref .scene)
            let collection = try .document.pointerIf(record, "master_collection")
            if not .document.schema.find(record.structure, "master_collection")
            {
                try .selectBases(ref placement, record)
            }
            else if collection
            {
                var visible: HashTable!{u64, bool}
                let hasLayer = try .readViewportObjects(record, savedLayer, ref visible)
                try .selectCollection(ref placement, collection, record.owner, hasLayer ? ref visible : null)
            }
        }
        else
        {
            for block in .document.blocks where .document.isMainBlock(block) and block.code == #run blockCode("OB")
            {
                try .selectObject(ref placement, block.address)
            }
        }

        .views.unit = unit
        let up = Quaternion.fromAxisAngle(Vector3.UnitX, -Math.ConstF32.Pi / 2)
        placement.adjustment = Matrix4x4.createTRS({}, up, {unit, unit, unit})
        try .addPlacement(ref placement)
        try .scaleAreaLights()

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

        try .animation.publish(ref .scene, ref .views, ref .materialStore)
        if .scene.meshes.isEmpty() and
           .scene.cameras.isEmpty() and
           .scene.lights.isEmpty() and
           .scene.animations.isEmpty() and
           .rigs.isEmpty()
        {
            fail UnsupportedFormatError{"Blender scene contains no supported meshes, cameras, lights or animation"}
        }
    }

    // Area lights take the size their objects' world scale gives them, which a light of the
    // scene keeps in its own dimensions.
    private mtd scaleAreaLights() fail
    {
        if .scene.lights.isEmpty()
        {
            return
        }

        let worlds = .scene.worldTransforms()
        for ref node, index in .scene.nodes where node.light != NoLight
        {
            let kind = .scene.lights[node.light].kind
            if kind != .Rect and kind != .Disk
            {
                continue
            }

            let world  = ref worlds[index]
            let width  = Vector3{world.m[0, 0], world.m[0, 1], world.m[0, 2]}.length() / .views.unit
            let height = Vector3{world.m[1, 0], world.m[1, 1], world.m[1, 2]}.length() / .views.unit
            if Math.isFinite(width) and Math.isFinite(height)
            {
                node.light = try .views.scaledLight(node.light, width, height, ref .scene)
            }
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
            else if objectAddress and (try .document.numberIf(base, "flag_from_collection")) & BaseVisibleInDefaultViewport
            {
                // Its collections are shown, so only the object hides itself, perhaps by a keyframe.
                let object = try .document.record(try .document.requireBlock(objectAddress, layer.owner), "Object")
                if try .hidesByAnimation(object)
                {
                    visible.add(objectAddress, true)
                }
            }

            address = try .document.pointerIf(base, "next")
            if seen.count % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        return true
    }

    // Before 2.80 a scene lists its objects itself, each on layers of which the scene shows some.
    private mtd selectBases(placement: *Placement, sceneRecord: Record) fail
    {
        let shown   = try .document.numberIf(sceneRecord, "lay", Swag.U32.Max)
        var address = try .document.first(sceneRecord, "base")
        var seen: HashTable!{u64, bool}
        while address
        {
            if seen.contains(address)
            {
                fail invalidError("Blender scene contains a cycle in its object bases")
            }

            seen.add(address, true)
            let base   = try .document.record(try .document.requireBlock(address, sceneRecord.owner), "Base")
            let object = try .document.pointerIf(base, "object")
            if object and try .document.numberIf(base, "lay", shown) & shown
            {
                try .selectObject(placement, object)
            }

            address = try .document.pointerIf(base, "next")
            if seen.count % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }
    }

    private mtd selectCollection(placement: *Placement, address, owner: u64, visible: maybe *const HashTable!{u64, bool} = null) fail
    {
        // A collection can have several parents. Follow visible paths and expand each member once.
        var pending:     Array!{struct {block: Block, closing: bool}}
        var collections: HashTable!{u64, bool}
        var links:       HashTable!{u64, bool}
        pending.add({try .document.requireBlock(address, owner), false})
        while not pending.isEmpty()
        {
            let item  = pending.popBack()
            let block = item.block
            if item.closing
            {
                collections.add(block.address, true)
                continue
            }

            if let state = collections.tryFind(block.address)
            {
                if not state.value
                {
                    fail invalidError("Blender collection hierarchy contains a cycle")
                }

                continue
            }

            if block.code == #run blockCode("ID")
            {
                .scene.noteIgnored("Blender linked libraries")
                continue
            }

            let group = try .document.record(block, "Collection")
            if placement.parent != NoNode and (try .document.numberIf(group, "flag")) & HiddenInViewport
            {
                continue
            }

            collections.add(block.address, false)
            pending.add({block, true})
            links.clear()
            var link  = try .collectionList(group, "gobject")
            while link
            {
                if links.contains(link)
                {
                    fail invalidError("Blender collection contains a repeated object link")
                }

                links.add(link, true)
                let member        = try .document.record(try .document.requireBlock(link, group.owner), "CollectionObject")
                let objectAddress = try .document.pointer(member, try .document.field(member, "ob"))
                if objectAddress and (not visible or visible.contains(objectAddress))
                {
                    try .selectObject(placement, objectAddress)
                }

                link = try .document.pointer(member, try .document.field(member, "next"))
            }

            link = try .collectionList(group, "children")
            while link
            {
                if links.contains(link)
                {
                    fail invalidError("Blender collection contains a repeated child link")
                }

                links.add(link, true)
                let child        = try .document.record(try .document.requireBlock(link, group.owner), "CollectionChild")
                let childAddress = try .document.pointer(child, try .document.field(child, "collection"))
                if childAddress
                {
                    pending.add({try .document.requireBlock(childAddress, group.owner), false})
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

    private mtd selectObject(placement: *Placement, address: u64) fail
    {
        if placement.selected.contains(address)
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
        if placement.parent != NoNode and try .isHidden(object) and not try .hidesByAnimation(object)
        {
            return
        }

        let kind   = try .document.numberIf(object, "type")
        let flags = try .document.numberIf(object, "transflag")
        if flags & ParticleDuplicates
        {
            .scene.noteIgnored("Blender particle instances (make the instances real before saving)")
        }

        if flags & (InstancesOnVertices | InstancesOnFaces)
        {
            if kind == MeshObject and try .canDuplicate(object)
            {
                placement.duplicators.add(address)
            }
            else
            {
                .scene.noteIgnored("Blender instances of a modified mesh (make the instances real before saving)")
            }
        }

        switch kind
        {
        case 3, 4, 5: .scene.noteIgnored("Blender surfaces, texts and metaballs (convert them to meshes before saving)")
        case 26, 30:  .scene.noteIgnored("Blender grease pencil")
        case 27:      .scene.noteIgnored("Blender hair curves (convert them to mesh geometry before saving)")
        case 28:      .scene.noteIgnored("Blender point clouds (convert them to meshes before saving)")
        case 29:      .scene.noteIgnored("Blender volumes")
        }

        let instance      = try .instanceCollection(object)
        let animatedEmpty = kind == 0 and (try .document.pointerIf(object, "adt")) != 0
        if kind == MeshObject or
           kind == CameraObject or
           kind == LightObject or
           kind == ArmatureObject or
           kind == CurveObject or
           animatedEmpty or
           instance
        {
            placement.selected.add(address, true)
            placement.activeObjects.add(address)
        }
    }

    // Reports whether the stored mesh is the one Blender places instances on. A modifier or shape
    // keys change it in ways that only Blender evaluates.
    private mtd const canDuplicate(object: Record)->bool fail
    {
        if .document.schema.find(object.structure, "modifiers")
        {
            var link = try .document.first(object, "modifiers")
            var seen: HashTable!{u64, bool}
            while link
            {
                let block = try .document.requireBlock(link, object.owner)
                if seen.contains(link) or block.structure >= .document.schema.structures.count
                {
                    fail invalidError("Blender modifier list is invalid")
                }

                seen.add(link, true)
                let type     = .document.schema.structures[block.structure].name.toString()
                let modifier = try .document.record(block, type)
                let base     = type == "ModifierData" ? modifier : try .document.embedded(modifier, try .document.field(modifier, "modifier"))
                // Only modifiers shown in the viewport change the evaluated mesh.
                if (try .document.numberIf(base, "mode")) & 1
                {
                    return false
                }

                link = try .document.pointerIf(base, "next")
            }
        }

        let data = try .document.pointerIf(object, "data")
        if not data
        {
            return false
        }

        let block = try .document.requireBlock(data, object.owner)
        if block.code == #run blockCode("ID")
        {
            return false
        }

        return not try .document.pointerIf(try .document.record(block, "Mesh"), "key")
    }

    // Children of a duplicator appear once per element of its mesh, not at their own place.
    private mtd findDuplicated(placement: *Placement) fail
    {
        for duplicator in placement.duplicators
        {
            for address in placement.activeObjects
            {
                let object = try .document.record(try .document.requireBlock(address), "Object")
                if try .document.pointer(object, try .document.field(object, "parent")) != duplicator
                {
                    continue
                }

                let kind  = try .document.numberIf(object, "type")
                let flags = try .document.numberIf(object, "transflag")
                if kind == ArmatureObject or
                   (kind == MeshObject and (try .document.armatureModifier(object, ref .scene)).armature)
                {
                    .scene.noteIgnored("Blender instances of an armature or a skinned mesh (make the instances real before saving)")
                }
                else if flags & (InstancesOnVertices | InstancesOnFaces)
                {
                    .scene.noteIgnored("Blender nested duplicators (make the instances real before saving)")
                }
                else
                {
                    placement.duplicated.add(address, duplicator)
                }
            }
        }
    }

    private mtd addDuplicates(placement: *Placement) fail
    {
        for duplicator in placement.duplicators
        {
            let parent = unwrap placement.objects.tryFind(duplicator)
            let node   = parent.value
            let object = try .document.record(try .document.requireBlock(duplicator), "Object")
            let data   = try .document.requireBlock(try .document.pointerIf(object, "data"), object.owner)
            let mesh   = try .document.record(data, "Mesh")
            let flags  = try .document.numberIf(object, "transflag")
            let limit  = Math.min(.options.maxVertices, cast(u64, Swag.U32.Max))
            let source = try .document.duplicatorMesh(mesh, limit, ref .scene)
            let onFaces = (flags & InstancesOnFaces) != 0
            let factor  = try .document.floatIf(object, "dupfacesca", 1)
            let count   = onFaces ? (source.starts.isEmpty() ? 0_u64 : source.starts.count - 1) : source.positions.count
            for address in placement.activeObjects
            {
                let owner = placement.duplicated.tryFind(address)
                if not owner or owner.value != duplicator
                {
                    continue
                }

                let child         = try .document.record(try .document.requireBlock(address), "Object")
                let track         = try .document.numberIf(child, "trackflag")
                let up            = try .document.numberIf(child, "upflag")
                let parentInverse = try .document.objectParentInverse(child)
                for element in count
                {
                    let spot = onFaces ? source.facePlacement(element, (flags & InstancesScaled) != 0, factor, parentInverse)
                               : source.vertexPlacement(element, (flags & InstancesRotated) != 0, track, up)
                    try .addDuplicate(placement, address, child, node, spot, parentInverse)
                    if element % 256 == 0
                    {
                        try checkImportCancellation("Blender")
                    }
                }
            }
        }
    }

    // One instance: a node at the element, the child with its own transform, then its content.
    private mtd addDuplicate(placement: *Placement, address: u64, object: Record, parent: u32, spot: DuplicatePlacement,
                             parentInverse: Matrix4x4) fail
    {
        let name   = try .document.idName(object)
        let anchor = try .addDuplicateNode(parent, name, Matrix4x4.createTranslation(spot.center))
        let child  = try .addDuplicateNode(anchor, name, try .document.objectTransform(object, parentInverse))
        .scene.nodes[child].visible = not try .hidesByAnimation(object)
        try .animation.addObject(child, object, parentInverse)

        var content = child
        if spot.frame != Matrix4x4.createIdentity()
        {
            content = try .addDuplicateNode(child, name, spot.frame)
        }

        let data = try .document.pointerIf(object, "data")
        let kind = try .document.numberIf(object, "type")
        if data
        {
            switch kind
            {
            case CameraObject:
                .scene.nodes[content].camera = try .views.camera(data, ref .scene)

            case LightObject:
                .scene.nodes[content].light = try .views.light(data, ref .scene)

            case MeshObject, CurveObject:
                placement.meshObjects.add({object, data, content, address})
            }
        }

        let collection = try .instanceCollection(object)
        if collection
        {
            placement.instances.add({collection, object.owner, content})
        }
    }

    private mtd addDuplicateNode(parent: u32, name: String, matrix: Matrix4x4)->u32 fail
    {
        if .scene.nodes.count >= Math.min(.options.maxNodes, cast(u64, NoNode)) or
           .instancedNodes >= maxInstancedNodes()
        {
            fail limitError("Blender scene exceeds the output node limit")
        }

        for row in 4
        {
            for column in 4 where not Math.isFinite(matrix.m[row, column])
            {
                fail invalidError("Blender instance transform is not finite")
            }
        }

        .instancedNodes += 1
        let index = cast(u32, .scene.nodes.count)
        .scene.nodes.add({name: name, hasMatrix: true, matrix: matrix})
        .scene.nodes[parent].children.add(index)
        return index
    }

    private mtd const isHidden(object: Record)->bool fail
    {
        let flags = try .document.numberIf(object, "visibility_flag", try .document.numberIf(object, "restrictflag"))
        return (flags & HiddenInViewport) != 0
    }

    // Reports whether the object is hidden in the saved frame by its own, animated, visibility.
    private mtd const hidesByAnimation(object: Record)->bool fail
    {
        if not try .isHidden(object) or not try .document.pointerIf(object, "adt")
        {
            return false
        }

        var notices: Scene
        return try .animation.animatesVisibility(object, ref notices)
    }

    private mtd const instanceCollection(object: Record)->u64 fail
    {
        if not ((try .document.numberIf(object, "transflag")) & DuplicateCollection)
        {
            return 0
        }

        // SDNA can keep the older stored names after a field is renamed in Blender's API.
        let field = try .document.fieldAny(object, "instance_collection", "dup_group")
        return try .document.pointer(object, field)
    }

    private mtd addPlacement(placement: *Placement) fail
    {
        try .findDuplicated(placement)
        for address, index in placement.activeObjects
        {
            discard try .addObject(placement, address, 0)
            if index % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        try .addDuplicates(placement)

        // Meshes come once the hierarchy is known. An armature can then be a child of the mesh it
        // deforms: the mesh needs the rig, and the rig only needs the node of the mesh. A rig
        // added here can bring more mesh parents, which join the end of the list.
        var next = 0_u64
        while next < placement.meshObjects.count
        {
            let pending = placement.meshObjects[next]
            try .addMeshObject(placement, pending)
            next += 1
            if next % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        for instance in placement.instances
        {
            try .addInstance(instance)
        }
    }

    private mtd addInstance(instance: CollectionInstance) fail
    {
        for ancestor in .instancePath where ancestor == instance.address
        {
            fail invalidError("Blender collection instances contain a cycle")
        }

        if .instancePath.count >= MaxInstanceDepth
        {
            fail limitError("Blender collection instances are nested too deeply")
        }

        let block = try .document.requireBlock(instance.address, instance.owner)
        if block.code == #run blockCode("ID")
        {
            .scene.noteIgnored("Blender linked libraries")
            return
        }

        let group  = try .document.record(block, "Collection")
        let field  = try .document.fieldAny(group, "instance_offset", "dupli_ofs")
        let offset = .document.reader.vectorAt(try .document.fieldOffset(group, field, 12))
        if not offset.isFinite()
        {
            fail invalidError("Blender collection instance offset is not finite")
        }

        .instancePath.add(instance.address)
        defer discard .instancePath.popBack()

        // In row-vector order the prototype's world matrix precedes the negative offset and the instancer.
        var placement = Placement{parent: instance.parent, adjustment: Matrix4x4.createTranslation(-offset)}
        try .selectCollection(ref placement, instance.address, instance.owner)
        try .addPlacement(ref placement)
    }

    private mtd addObject(placement: *Placement, address, depth: u64)->u32 fail
    {
        let pending = NoNode
        if let entry = placement.objects.tryFind(address)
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

        placement.objects.add(address, pending)
        let object        = try .document.record(try .document.requireBlock(address), "Object")
        let parentAddress = try .document.pointer(object, try .document.field(object, "parent"))
        var parent        = pending
        if parentAddress
        {
            let block = try .document.requireBlock(parentAddress)
            if block.code == #run blockCode("OB")
            {
                parent = try .addObject(placement, parentAddress, depth + 1)
            }
            else
            {
                .scene.noteIgnored("Blender linked libraries")
            }
        }

        var node = Node{name: try .document.idName(object), hasMatrix: true}
        var parentWorld = Matrix4x4.createIdentity()     // Where the parent is, in Blender's axes.
        node.visible = not try .hidesByAnimation(object)
        var adjustment = placement.adjustment
        if parent != pending
        {
            adjustment = try .document.objectParentInverse(object)
            let parentType = try .document.objectParentType(object)
            if parentType == BoneParent
            {
                let boneName = try .document.name(object, try .document.field(object, "parsubstr"))
                let rig      = placement.armatures.tryFind(parentAddress)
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
            else if parentType == VertexParent
            {
                // The object follows one vertex of its parent, but neither its rotation nor its scale.
                let holder = try .document.record(try .document.requireBlock(parentAddress), "Object")
                let (point, isFound) = try .document.parentVertex(holder, try .document.numberIf(object, "par1"), ref .scene)
                if isFound
                {
                    parentWorld = try .document.objectWorld(holder)
                    let move    = Matrix4x4.createTranslation(parentWorld.transformPoint(point))
                    adjustment  = adjustment.multiplied(move).multiplied(parentWorld.inverted())
                }
                else
                {
                    .scene.noteIgnored(Format.toString("Blender unsupported vertex parent for %", node.name).toString())
                }
            }
            else if parentType != ObjectParent and parentType != SkeletonParent
            {
                .scene.noteIgnored(Format.toString("Blender unsupported three-vertex parent for %", node.name).toString())
            }
        }

        let (onPath, isOnPath) = try .document.pathPlacement(object, ref .scene)
        if isOnPath
        {
            // The constraint moves the object in the world, before the change of axes of a root.
            var above: Matrix4x4 = Matrix4x4.createIdentity()
            if parent != pending
            {
                above = try .document.objectWorld(try .document.record(try .document.requireBlock(parentAddress), "Object"))
            }

            let move = above.multiplied(Matrix4x4.createTranslation(onPath)).multiplied(above.inverted())
            adjustment = parent != pending ? adjustment.multiplied(move) : move.multiplied(adjustment)
        }

        node.matrix = try .document.objectTransform(object, adjustment)
        let data = try .document.pointerIf(object, "data")
        let kind = try .document.numberIf(object, "type")
        // A duplicator places the content of its children itself, and can hide its own mesh.
        var selected = placement.selected.contains(address) and not placement.duplicated.contains(address)
        if selected and kind == MeshObject and placement.duplicators.contains(address)
        {
            selected = ((try .document.numberIf(object, "duplicator_visibility_flag", ShowDuplicatorInViewport)) &
                        ShowDuplicatorInViewport) != 0
        }

        if selected and data
        {
            switch kind
            {
            case CameraObject:
                node.camera = try .views.camera(data, ref .scene)

            case LightObject:
                node.light = try .views.light(data, ref .scene)
            }
        }

        let instanced = placement.parent != NoNode
        var nodeLimit = Math.min(.options.maxNodes, cast(u64, NoNode))
        if instanced
        {
            nodeLimit = Math.min(nodeLimit, .scene.nodes.count + (maxInstancedNodes() - .instancedNodes))
        }

        if .scene.nodes.count >= nodeLimit
        {
            fail limitError("Blender scene exceeds the output node limit")
        }

        let index = cast(u32, .scene.nodes.count)
        .scene.nodes.add(#move node)
        if parent == pending
        {
            parent = placement.parent
        }

        if parent != pending
        {
            .scene.nodes[parent].children.add(index)
        }
        else
        {
            .scene.roots.add(index)
        }

        placement.objects.add(address, index)
        try .animation.addObject(index, object, adjustment)
        if kind == ArmatureObject and data
        {
            var rig = ArmatureRig{node: index}
            try rig.read(.document, object, data, nodeLimit, ref .scene)
            if not rig.joints.isEmpty()
            {
                for pose in rig.poses
                {
                    try .animation.addBone(index, pose.node, pose.channel, pose.restLocal, pose.connected)
                }

                rig.poses.clear()
                placement.armatures.add(address, cast(u32, .rigs.count))
                .rigs.add(#move rig)
            }
        }

        if instanced
        {
            .instancedNodes += .scene.nodes.count - index
        }

        if selected and data and (kind == MeshObject or kind == CurveObject)
        {
            placement.meshObjects.add({object, data, index})
        }

        if selected
        {
            let collection = try .instanceCollection(object)
            if collection
            {
                placement.instances.add({collection, object.owner, index})
            }
        }

        return index
    }

    private mtd addMeshObject(placement: *Placement, source: PendingMesh) fail
    {
        if (try .document.numberIf(source.object, "type")) == CurveObject
        {
            let drawn = try .addCurve(source.data, source.object)
            if drawn != NoMesh
            {
                try .countPlacement(placement, source)
                .scene.nodes[source.node].mesh = drawn
            }

            return
        }

        var skin     = PendingSkin{node: source.node, rig: NoNode}
        let binding  = try .document.armatureModifier(source.object, ref .scene)
        if binding.armature
        {
            discard try .addObject(placement, binding.armature, 0)
            if let entry = placement.armatures.tryFind(binding.armature)
            {
                skin.rig = entry.value
            }
        }

        let mesh = try .addMesh(source.data, source.object, binding.mask, ref skin)
        if mesh == NoMesh
        {
            return
        }

        try .countPlacement(placement, source)
        let node = ref .scene.nodes[source.node]
        node.mesh    = mesh
        node.weights = .scene.meshes[mesh].weights
        if skin.rig != NoNode
        {
            .pendingSkins.add(skin)
        }
    }

    // Instanced collections and the elements of a duplicator add placements of one object.
    private mtd countPlacement(placement: *Placement, source: PendingMesh) fail
    {
        if placement.parent != NoNode or placement.duplicated.contains(source.address)
        {
            if .instancedMeshes >= .options.maxInstances
            {
                fail limitError("Blender scene exceeds the additional mesh placement limit")
            }

            .instancedMeshes += 1
        }
    }

    private mtd addCurve(address: u64, object: Record)->u32 fail
    {
        let block = try .document.requireBlock(address, object.owner)
        if block.code == #run blockCode("ID")
        {
            .scene.noteIgnored("Blender linked libraries")
            return NoMesh
        }

        // A curve takes no modifier: these report what its stack would add.
        discard try .document.armatureModifier(object, ref .scene)
        discard try .document.subsurfModifier(object, ref .scene)
        let record = try .document.record(block, "Curve")
        let slots  = try meshMaterials(.document, record, object)
        var key    = Format.toString("%", address)
        for binding in slots
        {
            key += Format.toString(":%", binding)
        }

        if let binding = .meshes.tryFind(key)
        {
            return binding.value.mesh
        }

        let maxVertices = Math.min(.options.maxVertices, cast(u64, Swag.U32.Max))
        var geometry = try .document.curveGeometry(record, slots.count, maxVertices - .usedVertices,
                                                   .options.maxIndices - .usedIndices, ref .scene)
        var mesh: Mesh
        mesh.name = try .document.idName(record)
        for slot in geometry.surfaces.count
        {
            var material = NoMaterial
            if slot < slots.count and (not geometry.surfaces[slot].indices.isEmpty() or not geometry.lines[slot].indices.isEmpty())
            {
                material = try .materialStore.material(slots[slot], [], ref .scene)
            }

            if not geometry.surfaces[slot].indices.isEmpty()
            {
                var part = #move geometry.surfaces[slot]
                part.material = material
                .usedIndices += part.indices.count
                try .appendPrimitive(ref mesh, #move part, maxVertices)
            }

            if not geometry.lines[slot].indices.isEmpty()
            {
                var lines = #move geometry.lines[slot]
                lines.material = material
                .usedIndices += lines.indices.count
                .usedVertices += Math.min(lines.positions.count, maxVertices - .usedVertices)
                mesh.marks.add(#move lines)
            }
        }

        var index = NoMesh
        if not mesh.primitives.isEmpty() or not mesh.marks.isEmpty()
        {
            index = cast(u32, .scene.meshes.count)
            .scene.meshes.add(#move mesh)
        }

        .meshes.add(key, {mesh: index})
        return index
    }

    private mtd addMesh(address: u64, object: Record, mask: DeformMask, skin: *PendingSkin)->u32 fail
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
        var shared = Format.toString("%", address)
        for binding in slots
        {
            shared += Format.toString(":%", binding)
        }

        let subsurf = try .document.subsurfModifier(object, ref .scene)
        if subsurf.levels
        {
            shared += Format.toString(":subdivision:%:%:%:%:%:%:%", subsurf.levels, subsurf.isSimple, subsurf.useCreases,
                                      subsurf.useLimitSurface, subsurf.keepsCorners, subsurf.uvSmooth, subsurf.quality)
        }

        // Joint weights depend on the source object's vertex groups. Repeated placements of
        // that object reuse geometry, with a different skin binding for each armature placement.
        var key = shared
        if skin.rig != NoNode
        {
            key += Format.toString(":object:%", object.offset)
        }

        if let binding = .meshes.tryFind(key)
        {
            if binding.value.mesh == NoMesh
            {
                skin.rig = NoNode
            }

            skin.ownJoint = binding.value.ownJoint
            return binding.value.mesh
        }

        var source = try MeshSource.read(.document, record, ref .scene)
        let limit  = Math.min(.options.maxVertices, cast(u64, Swag.U32.Max))
        var marks: Array!{MarkSet}
        if not source.vertexCount
        {
            source.vertexCount = try .document.count(record, "verts_num", "totvert")
        }

        marks = try source.looseMarks(.document, record, limit - .usedVertices)
        var weights: JointInfluences
        if skin.rig != NoNode
        {
            weights = try .document.rigWeights(record, object, source.vertexCount, ref .rigs[skin.rig],
                                               ref .deformElements, mask)
            if weights.influences.isEmpty()
            {
                skin.rig = NoNode
                key      = #move shared
                if let binding = .meshes.tryFind(key)
                {
                    return binding.value.mesh
                }
            }
        }

        let shapes = try ShapeKeys.read(.document, record, object, source.vertexCount, ref .deformElements, ref .scene)
        if shapes.basis.offset
        {
            source.positions = shapes.basis
        }

        let maxVertices  = Math.min(.options.maxVertices, cast(u64, Swag.U32.Max))
        let remaining    = maxVertices - .usedVertices
        let controlCount = source.vertexCount
        var surface: Usd.Subdivision
        var isSubdivided = false
        if subsurf.levels and source.faceCount
        {
            let levels = source.subdivisionLevels(subsurf, remaining, .options.maxIndices - .usedIndices, ref .scene)
            if levels
            {
                var split = try source.subdivide(.document, record, subsurf, levels, remaining, ref .scene)
                source       = #move split.source
                surface      = #move split.surface
                isSubdivided = true
                if skin.rig != NoNode
                {
                    weights = subdividedInfluences(ref weights, ref surface, cast(u32, .rigs[skin.rig].joints.count))
                }
            }
        }

        var assigned, shapeVertices: Array!{u32}
        let shapeSources = (shapes.targetCount or skin.rig != Swag.U32.Max) ? ref shapeVertices : null
        var issue: PolygonIssue
        var primitive = try source.build(.document, remaining, .options.maxIndices - .usedIndices, slots.count, ref assigned, shapeSources, ref issue)
        if issue.reason != .None
        {
            try issue.report(ref .scene, .options, "Blender", try .document.idName(record))
        }

        if primitive.indices.isEmpty()
        {
            skin.rig = Swag.U32.Max
            if marks.isEmpty()
            {
                .meshes.add(key, {mesh: NoMesh})
                return NoMesh
            }
        }

        .usedIndices += primitive.indices.count
        var mesh: Mesh
        mesh.name = try .document.idName(record)
        let morphBudget = maxMorphOffsets() - .usedMorphOffsets
        var splitSurface: maybe *const Usd.Subdivision
        if isSubdivided
        {
            splitSurface = ref surface
        }

        if not primitive.indices.isEmpty()
        {
            try shapes.apply(.document, ref primitive, shapeVertices.toSlice(), ref mesh.weights, morphBudget,
                             controlCount, splitSurface)
        }
        if skin.rig != Swag.U32.Max
        {
            let ownJoint = cast(u32, .rigs[skin.rig].joints.count)
            skin.ownJoint = weights.apply(ref primitive, shapeVertices.toSlice(), ownJoint)
        }

        for ref set in marks
        {
            .usedVertices += Math.min(set.positions.count, maxVertices - .usedVertices)
            mesh.marks.add(#move set)
        }

        if primitive.indices.isEmpty()
        {
            // Wires and dots alone.
        }
        else if slots.count <= 1
        {
            if not slots.isEmpty()
            {
                primitive.material = try .materialStore.material(slots[0], source.uvSets.toSlice(), ref .scene)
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
                part.material     = try .materialStore.material(slots[slot], source.uvSets.toSlice(), ref .scene)
                try .appendPrimitive(ref mesh, #move part, maxVertices)
            }
        }

        let index = cast(u32, .scene.meshes.count)
        .scene.meshes.add(#move mesh)
        .meshes.add(key, {mesh: index, ownJoint: skin.ownJoint})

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

        if offsets > maxMorphOffsets() - .usedMorphOffsets
        {
            fail limitError("Blender tangent generation exceeds the morph offset limit")
        }

        .usedVertices     += vertices
        .usedMorphOffsets += offsets
        mesh.primitives.add(#move primitive)
    }
}
