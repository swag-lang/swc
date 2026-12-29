#global namespace Blender

using Core, Core.Math, Core.Errors

const VertexParent = 5_u64

private const FollowPathConstraint = 4_u64
private const ConstraintDisabled   = 1_u64 << 2
private const ConstraintOff        = 1_u64 << 9

private const PathFollowsCurve  = 1_u64 << 0
private const PathFixedPosition = 1_u64 << 1

impl Document
{
    // Returns the world matrix of an object in Blender's axes, from its chain of object parents.
    mtd const objectWorld(object: Record, depth: u64 = 0)->Matrix4x4 fail
    {
        let parent = try .pointerIf(object, "parent")
        if not parent or depth >= 256
        {
            return try .objectTransform(object, Matrix4x4.createIdentity())
        }

        let block = try .requireBlock(parent, object.owner)
        if block.code != #run blockCode("OB")
        {
            return try .objectTransform(object, Matrix4x4.createIdentity())
        }

        let above = try .objectWorld(try .record(block, "Object"), depth + 1)
        return (try .objectTransform(object, try .objectParentInverse(object))).multiplied(above)
    }

    // Returns where the stored vertex `vertex` of the mesh of `object` is, in the object's space.
    mtd const parentVertex(object: Record, vertex: u64, scene: *Scene)->(Vector3, bool) fail
    {
        let data = try .pointerIf(object, "data")
        if not data or (try .numberIf(object, "type")) != 1
        {
            return (Vector3{}, false)
        }

        let block = try .requireBlock(data, object.owner)
        if block.code == #run blockCode("ID")
        {
            return (Vector3{}, false)
        }

        let mesh  = try .record(block, "Mesh")
        let count = try .count(mesh, "verts_num", "totvert")
        if vertex >= count
        {
            return (Vector3{}, false)
        }

        if (try .pointerIf(mesh, "key")) or (try .first(object, "modifiers"))
        {
            scene.noteIgnored("Blender vertex parent on a mesh that shape keys or modifiers change")
        }

        var position: Vector3
        let attribute = try .attribute(mesh, .Position, count)
        if attribute.offset
        {
            position = .reader.vectorAt(attribute.at(vertex))
        }
        else
        {
            let values = try .requireBlock(try .pointerIf(mesh, "mvert"), mesh.owner)
            let record = try .record(values, "MVert", vertex)
            position = .reader.vectorAt(try .fieldOffset(record, try .field(record, "co"), 12))
        }

        if not position.isFinite()
        {
            fail invalidError("Blender vertex position is not finite")
        }

        return (position, true)
    }

    // Returns where the Follow Path constraint of `object` places it, which its own transform then
    // moves. Reports the constraints the import leaves out.
    mtd const pathPlacement(object: Record, scene: *Scene)->(Vector3, bool) fail
    {
        var result: Vector3
        var found = false
        if not .schema.find(object.structure, "constraints")
        {
            return (result, found)
        }

        var link = try .first(object, "constraints")
        var seen: HashTable!{u64, bool}
        while link
        {
            if seen.contains(link)
            {
                fail invalidError("Blender constraint list contains a cycle")
            }

            seen.add(link, true)
            let constraint = try .record(try .requireBlock(link, object.owner), "bConstraint")
            link = try .pointerIf(constraint, "next")
            if (try .numberIf(constraint, "flag")) & (ConstraintDisabled | ConstraintOff)
            {
                continue
            }

            let influence = try .floatIf(constraint, "enforce", 1)
            if not (influence > 0)
            {
                continue
            }

            if (try .numberIf(constraint, "type")) != FollowPathConstraint or found or influence < 1
            {
                scene.noteIgnored("Blender object constraints (bake them with Bake Action, Visual Keying)")
                continue
            }

            let data   = try .record(try .requireBlock(try .pointerIf(constraint, "data"), constraint.owner), "bFollowPathConstraint")
            let target = try .pointerIf(data, "tar")
            if not target
            {
                continue
            }

            let block = try .requireBlock(target, object.owner)
            if block.code != #run blockCode("OB")
            {
                scene.noteIgnored("Blender path constraints on linked objects")
                continue
            }

            let holder = try .record(block, "Object")
            if (try .numberIf(holder, "type")) != CurveObject
            {
                continue
            }

            let curve = try .record(try .requireBlock(try .pointerIf(holder, "data"), holder.owner), "Curve")
            let (path, isCyclic) = try .curvePath(curve, scene)
            if path.count < 2
            {
                continue
            }

            let flags = try .numberIf(data, "followflag")
            if flags & PathFollowsCurve
            {
                scene.noteIgnored("Blender path constraint rotation (bake it with Bake Action, Visual Keying)")
            }

            // Fixed positions are a fraction of the path; else time runs over the frames of the path.
            var fraction = try .floatIf(data, "offset_fac", 0)
            if not (flags & PathFixedPosition)
            {
                let length = try .numberIf(curve, "pathlen", 100)
                let elapsed = try .floatIf(curve, "ctime", 0) - try .floatIf(data, "offset", 0)
                fraction = cast(f32, elapsed / Math.max(length, 1_u64))
            }

            if not Math.isFinite(fraction)
            {
                fail invalidError("Blender path position is not finite")
            }

            fraction = isCyclic ? fraction - Math.floor(fraction) : Math.clamp(fraction, 0_f32, 1_f32)
            var length = 0_f32
            let ends   = isCyclic ? path.count : path.count - 1
            for index in ends
            {
                length += (path[(index + 1) % path.count] - path[index]).length()
            }

            var left  = length * fraction
            var point = path[0]
            for index in ends
            {
                let step = path[(index + 1) % path.count] - path[index]
                let size = step.length()
                if left <= size or index + 1 == ends
                {
                    point = path[index] + step * (size > 0 ? Math.clamp(left / size, 0_f32, 1_f32) : 0)
                    break
                }

                left -= size
            }

            result = (try .objectWorld(holder)).transformPoint(point)
            found  = true
            if try .pointerIf(object, "adt") or try .pointerIf(curve, "adt")
            {
                scene.noteIgnored("Blender animated path constraints (bake them with Bake Action, Visual Keying)")
            }
        }

        return (result, found)
    }
}
