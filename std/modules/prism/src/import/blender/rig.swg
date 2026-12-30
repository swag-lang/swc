#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math, Core.Errors

const ArmatureObject = 25_u64

private const DeformVertexGroups = 1_u64
private const DeformEnvelopes    = 2_u64
private const PreserveVolume     = 4_u64
private const InvertVertexGroup  = 16_u64
private const BoneConnected      = 1_u64 << 4
private const BoneNoDeform       = 1_u64 << 12
private const BoneRelativeParent = 1_u64 << 23

struct RigJoint
{
    node:        u32
    inverseRest: Matrix4x4
    length:      f32
    relative:    bool
}

impl RigJoint
{
    // Prism's bone node transforms from the pose head. An ordinary Blender
    // attachment starts further along its Y axis. A relative attachment uses
    // the deformation from rest instead of the pose transform alone.
    mtd const attachment(factor: f32)->Matrix4x4
        => .relative ? .inverseRest : Matrix4x4.createTranslation({0, .length * factor, 0})
}

struct RigPose
{
    channel:   Record
    node:      u32
    restLocal: Matrix4x4
    connected: bool
}

struct ArmatureRig
{
    node:   u32
    joints: Array!{RigJoint}
    groups: HashTable!{String, u32}
    poses:  Array!{RigPose}
    private bones: HashTable!{String, u32}
}

impl ArmatureRig
{
    mtd read(document: *const Document, object: Record, address, maxNodes: u64, scene: *Scene) fail
        where ends .groups
        where ends .joints
        where ends .poses
        where ends scene.ignoredExtensions
        where ends scene.nodes
    {
        let block = try document.requireBlock(address, object.owner)
        if block.code == #run blockCode("ID")
        {
            scene.noteIgnored("Blender linked libraries")
            return
        }

        let armature = try document.record(block, "bArmature")
        var channels: HashTable!{String, Record}
        let poseAddress = try document.pointerIf(object, "pose")
        if poseAddress
        {
            let pose = try document.record(try document.requireBlock(poseAddress, object.owner), "bPose")
            var link = try document.first(pose, "chanbase")
            while link
            {
                let channel = try document.record(try document.requireBlock(link, object.owner), "bPoseChannel")
                let name = try document.name(channel, try document.field(channel, "name"))
                if channels.contains(name)
                {
                    fail invalidError("Blender pose contains a repeated bone channel")
                }

                channels.add(name, channel)
                link = try document.pointerIf(channel, "next")
            }
        }

        struct PendingBone
        {
            address:       u64
            parent:        u32
            depth:         u32
            inverseParent: Matrix4x4
        }

        let first = try document.first(armature, "bonebase")
        var pending: Array!{PendingBone}
        pending.add({first, .node, 0, Matrix4x4.createIdentity()})
        var seen: HashTable!{u64, bool}
        while not pending.isEmpty()
        {
            let item = pending.popBack()
            if not item.address
            {
                continue
            }

            if seen.contains(item.address)
            {
                fail invalidError("Blender armature contains a cycle")
            }

            if item.depth >= 1024 or
               scene.nodes.count >= Math.min(maxNodes, cast(u64, Swag.U32.Max)) or
               .joints.count >= Swag.U16.Max
            {
                fail limitError("Blender armature exceeds the joint or node limit")
            }

            seen.add(item.address, true)
            let bone = try document.record(try document.requireBlock(item.address, armature.owner), "Bone")
            let name = try document.name(bone, try document.field(bone, "name"))
            let start = try document.fieldOffset(bone, try document.field(bone, "arm_mat"), 64)
            var rest: Matrix4x4
            for row in 4_u32
            {
                for column in 4_u32
                {
                    rest.m[row, column] = document.reader.floatAt(start + (row * 4 + column) * 4)
                }
            }

            let det = rest.determinant()
            if not Math.isFinite(det) or det == 0
            {
                fail invalidError("Blender joint rest transform is singular or non-finite")
            }

            let inverseRest = rest.inverted()
            let local = rest.multiplied(item.inverseParent)
            let nodeIndex = cast(u32, scene.nodes.count)
            var node = Node{name: name, hasMatrix: true, matrix: local}
            let flags = try document.numberIf(bone, "flag")
            let connected = (flags & BoneConnected) != 0
            if let entry = channels.tryFind(name)
            {
                let channel = entry.value
                node.matrix = (try document.poseBasis(channel, connected)).multiplied(local)
                .poses.add({channel, nodeIndex, local, connected})
                if document.schema.find(channel.structure, "constraints") and (try document.first(channel, "constraints"))
                {
                    scene.noteIgnored("Blender bone constraints and IK (bake the pose with Bake Action, Visual Keying)")
                }
            }

            if try document.numberIf(bone, "inherit_scale_mode") or flags & ((1_u64 << 9) | (1_u64 << 15) | (1_u64 << 22))
            {
                scene.noteIgnored("Blender alternate bone inheritance (bake the pose with Bake Action, Visual Keying)")
            }

            if not (flags & BoneNoDeform)
            {
                .groups.add(name, cast(u32, .joints.count))
            }

            let length = try document.floatIf(bone, "length", 0)
            .bones.add(name, cast(u32, .joints.count))
            .joints.add({nodeIndex, inverseRest, length, (flags & BoneRelativeParent) != 0})
            scene.nodes.add(#move node)
            scene.nodes[item.parent].children.add(nodeIndex)
            let next  = try document.pointerIf(bone, "next")
            let child = try document.first(bone, "childbase")
            pending.add({next, item.parent, item.depth, item.inverseParent})
            pending.add({child, nodeIndex, item.depth + 1, inverseRest})
            if .joints.count % 256 == 0
            {
                try checkImportCancellation("Blender")
            }
        }
    }

    mtd const findBone(name: string)->maybe *const RigJoint
        where result from .joints
    {
        if let found = .bones.tryFind(String.from(name))
        {
            return ref .joints[found.value]
        }

        return null
    }

    mtd const skin(scene: *const Scene, worlds: [..] const Matrix4x4, meshNode: u32, ownJoint: bool)->Skin fail
    {
        let armatureWorld = worlds[.node]
        let det = armatureWorld.determinant()
        if not Math.isFinite(det) or det == 0
        {
            fail invalidError("Blender armature object transform is singular or non-finite")
        }

        let meshInArmature = worlds[meshNode].multiplied(armatureWorld.inverted())
        var result = Skin{name: scene.nodes[.node].name, skeleton: .node}
        for joint in .joints
        {
            result.joints.add(joint.node)
            result.inverseBindMatrices.add(meshInArmature.multiplied(joint.inverseRest))
        }

        if ownJoint
        {
            result.joints.add(meshNode)
            result.inverseBindMatrices.add(Matrix4x4.createIdentity())
        }

        return result
    }
}

// The armature that deforms a mesh object, and the vertex group that limits it.
struct ArmatureBinding
{
    armature: u64
    mask:     DeformMask
}

impl Document
{
    mtd const armatureModifier(object: Record, scene: *Scene)->ArmatureBinding fail
        where ends scene.ignoredExtensions
    {
        var result: ArmatureBinding
        if not .schema.find(object.structure, "modifiers")
        {
            return result
        }

        var link: u64
        link = try .first(object, "modifiers")
        var seen: HashTable!{u64, bool}
        while link
        {
            let block = try .requireBlock(link, object.owner)
            if seen.contains(link) or block.structure >= .schema.structures.count
            {
                fail invalidError("Blender modifier list is invalid")
            }

            seen.add(link, true)
            let type = .schema.structures[block.structure].name.toString()
            let modifier = try .record(block, type)
            let base = type == "ModifierData" ? modifier : try .embedded(modifier, try .field(modifier, "modifier"))
            link = try .pointerIf(base, "next")
            if not ((try .numberIf(base, "mode")) & 1)
            {
                continue
            }

            if type == "NodesModifierData" or type == "ParticleSystemModifierData"
            {
                scene.noteIgnored("Blender evaluated geometry and instances (apply the modifier or make the instances real before saving)")
            }

            if type != "ArmatureModifierData"
            {
                continue
            }

            let flags = try .numberIf(modifier, "deformflag")
            let mask = try .name(modifier, try .field(modifier, "defgrp_name"))
            if flags & DeformEnvelopes
            {
                scene.noteIgnored("Blender bone envelopes (assign the weights to vertex groups before saving)")
            }

            if flags & PreserveVolume
            {
                scene.noteIgnored("Blender armature preserve volume")
            }

            if result.armature or (try .numberIf(modifier, "multi"))
            {
                scene.noteIgnored("Blender stacked armature modifiers (apply or bake them before saving)")
                continue
            }

            if flags & DeformVertexGroups
            {
                let target = try .pointerIf(modifier, "object")
                if target
                {
                    let owner = try .requireBlock(target, object.owner)
                    if owner.code == #run blockCode("ID")
                    {
                        scene.noteIgnored("Blender linked libraries")
                    }
                    else if owner.code == #run blockCode("OB")
                    {
                        result = {target, {mask, (flags & InvertVertexGroup) != 0}}
                    }
                }
            }
        }

        return result
    }
}
