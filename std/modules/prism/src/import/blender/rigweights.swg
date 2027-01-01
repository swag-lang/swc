#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math, Core.Errors

// A stored weight holds a 32-bit group and a 32-bit value.
private const MinDeformWeightBytes = 8_u64

// Points, groups and weights read over one import. Objects that share a mesh read its weights
// once each, so this bounds what a small file can ask for.
const MinDeformElements = 256_u64 * 1024 * 1024
func maxDeformElements()->u64 => hostLimit(MinDeformElements, 8)

// The vertex group of a modifier that limits its effect.
struct DeformMask
{
    group:  String     // Empty without a mask.
    invert: bool
}

impl Document
{
    // Returns how much of each point the named vertex group of a mesh covers, or nothing when the
    // mesh and object have no such group, which Blender then ignores as a mask.
    mtd const groupWeights(mesh, object: Record, points: u64, mask: DeformMask, elements: *u64)->Array!{f32} fail
    {
        if mask.group.isEmpty() or not points
        {
            return {}
        }

        let names = try .vertexGroupNames(mesh, object)
        var group = Swag.U64.Max
        for name, index in names where name == mask.group
        {
            group = index
            break
        }

        let vertices = group == Swag.U64.Max ? Block{} : try .deformVertices(mesh)
        if group == Swag.U64.Max
        {
            return {}
        }

        var result: #returntype
        result.resize(points)
        if vertices.address
        {
            let total = try .countDeformWeights(vertices, points)
            if points + total > maxDeformElements() - deref elements
            {
                fail limitError("Blender scene exceeds the deform weight limit")
            }

            deref elements += points + total
            for point in points
            {
                let vertex = try .record(vertices, "MDeformVert", point)
                let count  = try .count(vertex, "totweight", "totweight")
                if count
                {
                    let values = try .requireBlock(try .pointerIf(vertex, "dw"), vertex.owner)
                    for index in count
                    {
                        let item = try .record(values, "MDeformWeight", index)
                        if try .numberIf(item, "def_nr") == group
                        {
                            result[point] = Math.clamp(try .floatIf(item, "weight", 0), 0, 1)
                            break
                        }
                    }
                }

                if point % 4096 == 0
                {
                    try checkImportCancellation("Blender")
                }
            }
        }

        if mask.invert
        {
            for ref weight in result
            {
                deref weight = 1 - deref weight
            }
        }

        return result
    }

    // The names of the groups that the deform weights of a mesh index. Blender before 3.0 keeps
    // them on the object.
    private mtd const vertexGroupNames(mesh, object: Record)->Array!{String} fail
    {
        var result: #returntype
        let meshGroups = .schema.find(mesh.structure, "vertex_group_names")
        let groupOwner = meshGroups ? mesh : object
        let groupList  = meshGroups ? "vertex_group_names" : "defbase"
        if not .schema.find(groupOwner.structure, groupList)
        {
            return result
        }

        var seen: HashTable!{u64, bool}
        var link = try .first(groupOwner, groupList)
        while link
        {
            if seen.contains(link)
            {
                fail invalidError("Blender vertex groups contain a cycle")
            }

            seen.add(link, true)
            let group = try .record(try .requireBlock(link, groupOwner.owner), "bDeformGroup")
            result.add(try .name(group, try .field(group, "name")))
            link = try .pointerIf(group, "next")
        }

        return result
    }

    // `elements` adds up what the calls of one import read, and stays within `maxDeformElements()`.
    mtd const rigWeights(mesh, object: Record, points: u64, rig: *const ArmatureRig, elements: *u64,
                         mask: DeformMask = {})->JointInfluences fail
    {
        if not points or rig.groups.count == 0
        {
            return {}
        }

        let vertices = try .deformVertices(mesh)
        if not vertices.address
        {
            return {}
        }

        var groups: Array!{u32}
        for name in try .vertexGroupNames(mesh, object)
        {
            var joint = Swag.U32.Max
            if let entry = rig.groups.tryFind(name)
            {
                joint = entry.value
            }

            groups.add(joint)
        }

        if groups.isEmpty()
        {
            return {}
        }

        let total = try .countDeformWeights(vertices, points)
        let cost  = points + groups.count + total
        if cost > maxDeformElements() - deref elements
        {
            fail limitError("Blender scene exceeds the deform weight limit")
        }

        deref elements += cost
        var weights: Array!{JointInfluence}
        for point in points
        {
            let vertex = try .record(vertices, "MDeformVert", point)
            let count = try .count(vertex, "totweight", "totweight")
            if count
            {
                let address = try .pointerIf(vertex, "dw")
                let values = try .requireBlock(address, vertex.owner)
                for index in count
                {
                    let item = try .record(values, "MDeformWeight", index)
                    let group = try .numberIf(item, "def_nr")
                    if group >= groups.count or groups[group] == Swag.U32.Max
                    {
                        continue
                    }

                    let weight = try .floatIf(item, "weight", 0)
                    if weight > 0
                    {
                        weights.add({cast(u32, point), groups[group], Math.min(weight, 1_f32)})
                    }
                }
            }

            if point % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        if weights.isEmpty()
        {
            return {}
        }

        let result = JointInfluences.create(ref weights, points)
        let covered = try .groupWeights(mesh, object, points, mask, elements)
        if covered.isEmpty()
        {
            return result
        }

        // A masked point moves by the mask weight of the way to its deformed position: the rest
        // of its weight goes to the joint of the mesh node, which leaves it in place.
        var masked: Array!{JointInfluence}
        let ownJoint = cast(u32, rig.joints.count)
        for point in points
        {
            let start = result.starts[point]
            let end   = result.starts[point + 1]
            if start == end
            {
                continue
            }

            let amount = covered[point]
            for index in start until end where amount > 0
            {
                let influence = result.influences[index]
                masked.add({influence.point, influence.joint, influence.weight * amount})
            }

            if amount < 1
            {
                masked.add({cast(u32, point), ownJoint, 1 - amount})
            }
        }

        return JointInfluences.create(ref masked, points)
    }

    // A file stores the weights of each vertex apart, so their sum fits in the file. Vertices that
    // share one block would multiply them.
    private mtd const countDeformWeights(vertices: Block, points: u64)->u64 fail
    {
        let limit = .reader.bytes.count / MinDeformWeightBytes
        var total = 0_u64
        for point in points
        {
            let vertex = try .record(vertices, "MDeformVert", point)
            let count  = try .count(vertex, "totweight", "totweight")
            if count > limit - total
            {
                fail limitError("Blender mesh has more deform weights than its file can store")
            }

            total += count
            if point % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        return total
    }

    private mtd const deformVertices(mesh: Record)->Block fail
    {
        let direct = try .pointerIf(mesh, "dvert")
        if direct
        {
            return try .requireBlock(direct, mesh.owner)
        }

        let field = try .fieldAny(mesh, "vert_data", "vdata")
        let custom = try .embedded(mesh, field)
        let count = try .count(custom, "totlayer", "totlayer")
        if not count
        {
            return {}
        }

        let layers = try .requireBlock(try .pointerIf(custom, "layers"), mesh.owner)
        for index in count
        {
            let layer = try .record(layers, "CustomDataLayer", index)
            if try .numberIf(layer, "type") == 2 // CD_MDEFORMVERT
            {
                let address = try .pointerIf(layer, "data")
                if address
                {
                    return try .requireBlock(address, layer.owner)
                }
            }
        }

        return {}
    }
}
