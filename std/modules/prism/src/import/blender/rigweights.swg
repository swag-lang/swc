#global namespace Blender

using Core, Core.Math, Core.Errors

// A stored weight holds a 32-bit group and a 32-bit value.
private const MinDeformWeightBytes = 8_u64

// Points, groups and weights read over one import. Objects that share a mesh read its weights
// once each, so this bounds what a small file can ask for.
const MaxDeformElements = 256_u64 * 1024 * 1024

impl Document
{
    // `elements` adds up what the calls of one import read, and stays within `MaxDeformElements`.
    mtd const rigWeights(mesh, object: Record, points: u64, rig: *const ArmatureRig, elements: *u64)->JointInfluences fail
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

        let meshGroups = .schema.find(mesh.structure, "vertex_group_names")
        let groupOwner = meshGroups ? mesh : object
        let groupList = meshGroups ? "vertex_group_names" : "defbase"
        if not .schema.find(groupOwner.structure, groupList)
        {
            return {}
        }

        var groups: Array!{u32}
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
            let name = try .name(group, try .field(group, "name"))
            var joint = Swag.U32.Max
            if let entry = rig.groups.tryFind(name)
            {
                joint = entry.value
            }

            groups.add(joint)
            link = try .pointerIf(group, "next")
        }

        let total = try .countDeformWeights(vertices, points)
        let cost  = points + groups.count + total
        if cost > MaxDeformElements - deref elements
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

        return JointInfluences.create(ref weights, points)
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
